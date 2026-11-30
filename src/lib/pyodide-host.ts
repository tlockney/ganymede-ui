import { Contents, ContentsManager, KernelMessage, ServerConnection } from '@jupyterlab/services';
import type { KernelContentsConfig } from './kernel-relay';
import {
  canInterruptInPlace,
  createPyodideKernel,
  type GanymedePyodideKernel,
  PYODIDE_KERNEL_NAME,
  wrapDriveContents,
} from './pyodide-kernel';
import { UNISOLATED_INTERRUPT_REASON } from './state-reset';

export type HostChannel = 'shell' | 'control' | 'stdin' | 'iopub';
export type HostIncomingChannel = 'shell' | 'control' | 'stdin';

/**
 * Uniform lifecycle and messaging interface used by `src/kernel-host.ts` for
 * every in-app kernel type (both cdp-kernel and Pyodide, #292).
 */
export interface HostKernel {
  send(channel: HostIncomingChannel, msg: unknown): void;
  onMessage(listener: (channel: HostChannel, msg: unknown) => void): () => void;
  stop(): void;
  readonly closed: Promise<void>;
}

export interface PyodideHostOptions {
  id: string;
  /** Notebook folder relative to the server's contents root (for `/drive`). */
  location?: string;
  /** Run parameters (`GANYMEDE_PARAMS` JSON text), if any. */
  params?: string;
  /** Whether `%pip` / `micropip` may install unbundled packages (#294). */
  allowPackageInstalls?: boolean;
  /** Server contents API connection for DriveFS (`open()`, #292). */
  contents?: KernelContentsConfig;
  /** Test seam: provide a pre-built contents manager. */
  contentsManager?: Contents.IManager;
  /** Test seam: provide a custom kernel factory. */
  createKernel?: typeof createPyodideKernel;
  /** Test seam: override cross-origin isolation detection. */
  canInterruptInPlace?: () => boolean;
}

/**
 * Builds a stock `ContentsManager` talking to the app's in-process server with
 * header token authentication and `credentials: 'omit'`.
 *
 * `ganymede-server` sets a login cookie on token-authenticated API responses
 * that arrive without one; `credentials: 'omit'` prevents WebKit from storing
 * that cookie in `kernel.html`'s separate `WKWebsiteDataStore` (#557), so
 * cdp-kernel cells running in the same web view still have no server cookies.
 */
export function makeHostContentsManager(contents?: KernelContentsConfig): Contents.IManager {
  if (!contents) {
    return new ContentsManager({
      serverSettings: ServerConnection.makeSettings({
        init: { cache: 'no-store', credentials: 'omit' },
      }),
    });
  }
  const serverSettings = ServerConnection.makeSettings({
    baseUrl: contents.baseUrl,
    token: contents.token ?? '',
    appendToken: false,
    init: { cache: 'no-store', credentials: 'omit' },
  });
  return wrapDriveContents(new ContentsManager({ serverSettings }));
}

function statusMessage(
  executionState: KernelMessage.Status,
  parentHeader: KernelMessage.IHeader | Record<string, never> = {},
  extra?: Record<string, unknown>,
): KernelMessage.IStatusMsg {
  const session = 'session' in parentHeader ? parentHeader.session : '';
  return KernelMessage.createMessage({
    channel: 'iopub',
    msgType: 'status',
    session,
    parentHeader,
    content: {
      execution_state: executionState,
      ...extra,
    } as KernelMessage.IStatusMsg['content'],
  });
}

function replyMessage(
  channel: 'shell' | 'control',
  msgType: KernelMessage.MessageType,
  parentHeader: KernelMessage.IHeader,
  content: unknown,
): KernelMessage.IMessage {
  return {
    channel,
    header: {
      msg_id: crypto.randomUUID(),
      msg_type: msgType,
      session: parentHeader.session ?? '',
      username: parentHeader.username ?? '',
      date: new Date().toISOString(),
      version: '5.3',
    },
    parent_header: parentHeader,
    metadata: {},
    content,
  } as KernelMessage.IMessage;
}

/**
 * Runs a `GanymedePyodideKernel` behind the `HostKernel` protocol expected by
 * `src/kernel-host.ts` and `ganymede-kernel-host` (#292).
 *
 * Bridges the protocol gaps between JupyterLite's `BaseKernel` and a real
 * Jupyter kernel host:
 * - Emits `iopub` `status: starting` while Pyodide loads so toolbars show a
 *   loading state.
 * - Answers `kernel_info_request` on whichever channel (`shell` or `control`)
 *   it arrived on, required by `ganymede-kernel-host`'s startup nudge.
 * - Answers `comm_info_request` on `shell`.
 * - Delivers `input_reply`, `interrupt_request`, and `shutdown_request` out of
 *   band so they never deadlock behind a running cell.
 * - Handles `interrupt_request` in place via `SharedArrayBuffer` when
 *   cross-origin isolated, or terminates and restarts the Worker in place with
 *   `UNISOLATED_INTERRUPT_REASON` when not isolated (#295).
 */
export function startPyodideHostKernel(options: PyodideHostOptions): HostKernel {
  const isolated = options.canInterruptInPlace ?? canInterruptInPlace;
  const factory = options.createKernel ?? createPyodideKernel;
  const contentsManager = options.contentsManager ?? makeHostContentsManager(options.contents);
  // `kernel.html` intentionally runs with no service worker (#557), so DriveFS
  // only mounts when `coincident` (`crossOriginIsolated`) is available to serve
  // synchronous filesystem calls over `Atomics.wait` directly to this page.
  const mountDrive = Boolean((options.contentsManager || options.contents) && isolated());

  const listeners = new Set<(channel: HostChannel, msg: unknown) => void>();
  let resolveClosed!: () => void;
  const closed = new Promise<void>(resolve => {
    resolveClosed = resolve;
  });

  let stopped = false;
  let shutDown = false;
  let restarting = false;
  let activeExecute: KernelMessage.IExecuteRequestMsg | undefined;
  let queue: Promise<void> = Promise.resolve();

  const emit = (channel: HostChannel, msg: unknown) => {
    if (stopped) return;
    for (const listener of listeners) {
      listener(channel, msg);
    }
  };

  const finish = () => {
    resolveClosed();
  };

  let currentKernel!: GanymedePyodideKernel;

  const spawn = (): GanymedePyodideKernel => {
    const kernel = factory({
      id: options.id,
      name: PYODIDE_KERNEL_NAME,
      location: '',
      initialDirectory: options.location ?? '',
      params: options.params,
      contentsManager,
      mountDrive,
      allowPackageInstalls: options.allowPackageInstalls ?? true,
      sendMessage(msg) {
        if (stopped || kernel !== currentKernel) return;
        emit(msg.channel as HostChannel, msg);
      },
    });
    // If Pyodide fails to initialize unexpectedly (for example missing assets
    // or Worker crash), report the kernel closed rather than hanging startup.
    void kernel.ready.catch(() => {
      if (stopped || shutDown || restarting || kernel !== currentKernel || kernel.isDisposed) {
        return;
      }
      kernel.terminateWorker();
      kernel.dispose();
      finish();
    });
    return kernel;
  };

  currentKernel = spawn();

  const enqueue = (task: (kernel: GanymedePyodideKernel) => Promise<void>) => {
    const run = async () => {
      if (stopped || shutDown) return;
      const kernel = currentKernel;
      if (kernel.isDisposed) return;
      try {
        await kernel.ready;
      } catch {
        return;
      }
      if (stopped || shutDown || kernel !== currentKernel || kernel.isDisposed) return;
      await task(kernel);
    };
    queue = queue.then(run, run);
  };

  const handleInterrupt = (channel: 'shell' | 'control', msg: KernelMessage.IMessage) => {
    const kernel = currentKernel;
    if (stopped || shutDown) return;
    if (kernel.interrupt()) {
      emit('iopub', statusMessage('busy', msg.header));
      emit(channel, replyMessage(channel, 'interrupt_reply', msg.header, { status: 'ok' }));
      emit('iopub', statusMessage('idle', msg.header));
      return;
    }
    // Non-isolated fallback (#295): terminate the runaway Worker, notify clients
    // why state was reset, answer interrupt_reply, and restart a fresh kernel in place.
    if (restarting) {
      emit('iopub', statusMessage('busy', msg.header));
      emit(channel, replyMessage(channel, 'interrupt_reply', msg.header, { status: 'ok' }));
      emit('iopub', statusMessage('idle', msg.header));
      return;
    }
    restarting = true;
    const interrupted = activeExecute;
    activeExecute = undefined;
    kernel.terminateWorker();
    kernel.dispose();
    if (interrupted) {
      emit(
        'shell',
        replyMessage('shell', 'execute_reply', interrupted.header, {
          status: 'abort',
          execution_count: kernel.executionCount,
        }),
      );
      emit('iopub', statusMessage('idle', interrupted.header));
    }
    emit('iopub', statusMessage('restarting', {}, { reason: UNISOLATED_INTERRUPT_REASON }));
    emit('iopub', statusMessage('busy', msg.header));
    emit(channel, replyMessage(channel, 'interrupt_reply', msg.header, { status: 'ok' }));
    emit('iopub', statusMessage('idle', msg.header));

    const replacement = spawn();
    currentKernel = replacement;
    queue = replacement.ready
      .then(() => {
        if (stopped || shutDown || currentKernel !== replacement || replacement.isDisposed) return;
        restarting = false;
        emit('iopub', statusMessage('idle'));
      })
      .catch(() => {
        if (stopped || shutDown || currentKernel !== replacement) return;
        restarting = false;
        replacement.terminateWorker();
        replacement.dispose();
        finish();
      });
  };

  const handleShutdown = (channel: 'shell' | 'control', msg: KernelMessage.IMessage) => {
    if (stopped || shutDown) return;
    shutDown = true;
    const restart = Boolean((msg.content as { restart?: unknown } | undefined)?.restart);
    emit('iopub', statusMessage('busy', msg.header));
    emit(channel, replyMessage(channel, 'shutdown_reply', msg.header, { status: 'ok', restart }));
    emit('iopub', statusMessage('idle', msg.header));
    currentKernel.terminateWorker();
    currentKernel.dispose();
    finish();
  };

  return {
    send(channel, raw) {
      if (stopped || shutDown) return;
      const msg = raw as KernelMessage.IMessage;
      const msgType = msg?.header?.msg_type;
      if (!msgType) return;

      if (msgType === 'input_reply') {
        void currentKernel.inputReply(msg.content as KernelMessage.IInputReplyMsg['content']);
        return;
      }
      if (msgType === 'interrupt_request') {
        handleInterrupt(channel === 'control' ? 'control' : 'shell', msg);
        return;
      }
      if (msgType === 'shutdown_request') {
        handleShutdown(channel === 'control' ? 'control' : 'shell', msg);
        return;
      }
      if (msgType === 'kernel_info_request') {
        if (!currentKernel.isReady) {
          emit('iopub', statusMessage('starting'));
        }
        const replyChannel: 'shell' | 'control' = channel === 'control' ? 'control' : 'shell';
        enqueue(async kernel => {
          emit('iopub', statusMessage('busy', msg.header));
          const content = await kernel.kernelInfoRequest();
          if (stopped || shutDown || kernel !== currentKernel || kernel.isDisposed) return;
          emit(replyChannel, replyMessage(replyChannel, 'kernel_info_reply', msg.header, content));
          emit('iopub', statusMessage('idle', msg.header));
        });
        return;
      }
      if (msgType === 'comm_info_request') {
        enqueue(async kernel => {
          emit('iopub', statusMessage('busy', msg.header));
          const content = await kernel.commInfoRequest(
            msg.content as KernelMessage.ICommInfoRequestMsg['content'],
          );
          if (stopped || shutDown || kernel !== currentKernel || kernel.isDisposed) return;
          emit('shell', replyMessage('shell', 'comm_info_reply', msg.header, content));
          emit('iopub', statusMessage('idle', msg.header));
        });
        return;
      }

      enqueue(async kernel => {
        if (msgType === 'execute_request') {
          activeExecute = msg as KernelMessage.IExecuteRequestMsg;
        }
        try {
          await kernel.handleMessage(msg);
        } finally {
          if (activeExecute === msg) activeExecute = undefined;
        }
      });
    },

    onMessage(listener) {
      listeners.add(listener);
      if (!stopped && !shutDown && !currentKernel.isReady) {
        listener('iopub', statusMessage('starting'));
      }
      return () => {
        listeners.delete(listener);
      };
    },

    stop() {
      if (stopped) return;
      stopped = true;
      activeExecute = undefined;
      currentKernel.terminateWorker();
      currentKernel.dispose();
      finish();
    },

    closed,
  };
}
