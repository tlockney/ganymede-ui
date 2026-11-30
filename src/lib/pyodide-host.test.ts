import { type Contents, KernelMessage } from '@jupyterlab/services';
import { describe, expect, it, vi } from 'vitest';
import {
  decodeCoincidentBuffers,
  decodeCoincidentMessage,
  encodeCoincidentBuffers,
  encodeCoincidentMessage,
} from './coincident-buffers';
import { type HostChannel, makeHostContentsManager, startPyodideHostKernel } from './pyodide-host';
import { type GanymedePyodideKernel, wrapDriveContents } from './pyodide-kernel';
import { UNISOLATED_INTERRUPT_REASON } from './state-reset';

type SentEvent = { channel: HostChannel; msg: KernelMessage.IMessage };

interface FakePyodideKernel {
  id: string;
  name: string;
  isReady: boolean;
  isDisposed: boolean;
  executionCount: number;
  ready: Promise<void>;
  resolveReady: () => void;
  rejectReady: (err: Error) => void;
  kernelInfoRequest: ReturnType<typeof vi.fn>;
  commInfoRequest: ReturnType<typeof vi.fn>;
  handleMessage: ReturnType<typeof vi.fn>;
  inputReply: ReturnType<typeof vi.fn>;
  interrupt: ReturnType<typeof vi.fn>;
  terminateWorker: ReturnType<typeof vi.fn>;
  dispose: ReturnType<typeof vi.fn>;
  sendMessage: (msg: KernelMessage.IMessage) => void;
  options: Record<string, unknown>;
}

function makeFakeFactory(options: { canInterrupt?: boolean } = {}) {
  const created: FakePyodideKernel[] = [];
  const createKernel = vi.fn((opts: Record<string, unknown>) => {
    let resolveReady!: () => void;
    let rejectReady!: (err: Error) => void;
    const ready = new Promise<void>((res, rej) => {
      resolveReady = res;
      rejectReady = rej;
    });
    ready.catch(() => {});
    const sendMessage = opts.sendMessage as (msg: KernelMessage.IMessage) => void;
    const fake: FakePyodideKernel = {
      id: opts.id as string,
      name: opts.name as string,
      isReady: false,
      isDisposed: false,
      executionCount: 0,
      ready,
      resolveReady() {
        fake.isReady = true;
        resolveReady();
      },
      rejectReady(err: Error) {
        rejectReady(err);
      },
      kernelInfoRequest: vi.fn(async () => ({
        status: 'ok',
        protocol_version: '5.3',
        implementation: 'pyodide',
        implementation_version: '0.1.0',
        language_info: { name: 'python', version: '3.14' },
        banner: 'Pyodide',
        help_links: [],
      })),
      commInfoRequest: vi.fn(async () => ({ status: 'ok', comms: {} })),
      handleMessage: vi.fn(async (msg: KernelMessage.IMessage) => {
        sendMessage(
          KernelMessage.createMessage({
            channel: 'iopub',
            msgType: 'status',
            session: msg.header.session,
            parentHeader: msg.header,
            content: { execution_state: 'busy' },
          }),
        );
        sendMessage({
          channel: 'shell',
          header: {
            msg_id: crypto.randomUUID(),
            msg_type: 'execute_reply',
            session: msg.header.session,
            username: '',
            date: '',
            version: '5.3',
          },
          parent_header: msg.header,
          metadata: {},
          content: {
            status: 'ok',
            execution_count: ++fake.executionCount,
            payload: [],
            user_expressions: {},
          },
        } as KernelMessage.IMessage);
        sendMessage(
          KernelMessage.createMessage({
            channel: 'iopub',
            msgType: 'status',
            session: msg.header.session,
            parentHeader: msg.header,
            content: { execution_state: 'idle' },
          }),
        );
      }),
      inputReply: vi.fn(async () => {}),
      interrupt: vi.fn(() => options.canInterrupt ?? true),
      terminateWorker: vi.fn(),
      dispose: vi.fn(() => {
        fake.isDisposed = true;
      }),
      sendMessage,
      options: opts,
    };
    created.push(fake);
    return fake as unknown as GanymedePyodideKernel;
  });
  return { createKernel, created };
}

function req(
  channel: 'shell' | 'control' | 'stdin',
  msgType: string,
  content: Record<string, unknown> = {},
  id: string = crypto.randomUUID(),
): KernelMessage.IMessage {
  return {
    channel,
    header: {
      msg_id: id,
      msg_type: msgType as KernelMessage.MessageType,
      session: 'sess-1',
      username: '',
      date: '',
      version: '5.3',
    },
    parent_header: {},
    metadata: {},
    content,
  } as KernelMessage.IMessage;
}

describe('coincident binary buffer helpers', () => {
  it('round-trips Uint8Array and ArrayBuffer buffers through JSON serialization', () => {
    const pngHead = new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]);
    const slice = new Uint8Array([99, 1, 2, 3, 99]).subarray(1, 4);
    const raw = new Uint8Array([255, 0, 128]).buffer;

    const encoded = encodeCoincidentBuffers([pngHead, slice, raw]);
    const overJson = JSON.parse(JSON.stringify(encoded));
    const decoded = decodeCoincidentBuffers(overJson) as Uint8Array[];

    expect(decoded).toHaveLength(3);
    expect([...decoded[0]!]).toEqual([137, 80, 78, 71, 13, 10, 26, 10]);
    expect([...decoded[1]!]).toEqual([1, 2, 3]);
    expect([...decoded[2]!]).toEqual([255, 0, 128]);

    const msg = { type: 'comm_msg', content: { comm_id: 'c1' }, buffers: [pngHead] };
    const rt = decodeCoincidentMessage(JSON.parse(JSON.stringify(encodeCoincidentMessage(msg))));
    expect([...(rt.buffers![0] as Uint8Array)]).toEqual([137, 80, 78, 71, 13, 10, 26, 10]);
  });
});

describe('wrapDriveContents and makeHostContentsManager', () => {
  it('fills empty text content for mknod file saves and normalizes json file format', async () => {
    const save = vi.fn(async () => ({}) as Contents.IModel);
    const wrapped = wrapDriveContents({ save } as unknown as Contents.IManager);

    await wrapped.save('notes.txt', { type: 'file' });
    expect(save).toHaveBeenLastCalledWith('notes.txt', {
      type: 'file',
      content: '',
      format: 'text',
    });

    await wrapped.save('data.json', {
      type: 'file',
      format: 'json',
      content: { a: 1 },
    });
    expect(save).toHaveBeenLastCalledWith('data.json', {
      type: 'file',
      format: 'text',
      content: '{"a":1}',
    });

    await wrapped.save('img.bin', {
      type: 'file',
      format: 'base64',
      content: 'AQI=',
    });
    expect(save).toHaveBeenLastCalledWith('img.bin', {
      type: 'file',
      format: 'base64',
      content: 'AQI=',
    });
  });

  it('builds ContentsManager with credentials: omit and token header (never query token, #557)', () => {
    const mgr = makeHostContentsManager({
      baseUrl: 'http://127.0.0.1:8888/',
      token: 'secret-token',
    });
    expect(mgr.serverSettings.baseUrl).toBe('http://127.0.0.1:8888/');
    expect(mgr.serverSettings.token).toBe('secret-token');
    expect(mgr.serverSettings.appendToken).toBe(false);
    expect(mgr.serverSettings.init.credentials).toBe('omit');
  });
});

describe('startPyodideHostKernel', () => {
  it('emits starting while loading and answers kernel_info_request on both shell and control', async () => {
    const { createKernel, created } = makeFakeFactory();
    const events: SentEvent[] = [];

    const host = startPyodideHostKernel({
      id: 'k-py-1',
      location: 'Ganymede/trips',
      params: '{"n":2}',
      allowPackageInstalls: false,
      contents: { baseUrl: 'http://127.0.0.1:8888/', token: 'tok' },
      createKernel:
        createKernel as unknown as typeof import('./pyodide-kernel').createPyodideKernel,
      canInterruptInPlace: () => true,
    });

    expect(created).toHaveLength(1);
    expect(created[0]!.options).toMatchObject({
      id: 'k-py-1',
      name: 'python',
      location: '',
      initialDirectory: 'Ganymede/trips',
      params: '{"n":2}',
      mountDrive: true,
      allowPackageInstalls: false,
    });

    host.onMessage((channel, msg) => events.push({ channel, msg: msg as KernelMessage.IMessage }));

    // Immediately emits `starting` when listener attaches before Pyodide is ready.
    expect(events).toHaveLength(1);
    expect(events[0]!.channel).toBe('iopub');
    expect(events[0]!.msg.header.msg_type).toBe('status');
    expect((events[0]!.msg.content as { execution_state: string }).execution_state).toBe(
      'starting',
    );

    // ganymede-kernel-host's nudge probes both shell and control while loading.
    const shellProbe = req('shell', 'kernel_info_request', {}, 'ki-shell');
    const controlProbe = req('control', 'kernel_info_request', {}, 'ki-control');
    host.send('shell', shellProbe);
    host.send('control', controlProbe);

    // No kernel_info_reply until ready resolves.
    await Promise.resolve();
    expect(events.filter(e => e.msg.header.msg_type === 'kernel_info_reply')).toHaveLength(0);

    created[0]!.resolveReady();
    await vi.waitFor(() =>
      expect(events.filter(e => e.msg.header.msg_type === 'kernel_info_reply')).toHaveLength(2),
    );

    const replies = events.filter(e => e.msg.header.msg_type === 'kernel_info_reply');
    expect(replies[0]!.channel).toBe('shell');
    expect((replies[0]!.msg.parent_header as { msg_id?: string }).msg_id).toBe('ki-shell');
    expect(replies[1]!.channel).toBe('control');
    expect((replies[1]!.msg.parent_header as { msg_id?: string }).msg_id).toBe('ki-control');

    host.stop();
  });

  it('disables mountDrive when not cross-origin isolated (kernel.html has no service worker)', () => {
    const { createKernel, created } = makeFakeFactory();
    const host = startPyodideHostKernel({
      id: 'k-py-noiso',
      contents: { baseUrl: 'http://127.0.0.1:8888/', token: 'tok' },
      createKernel:
        createKernel as unknown as typeof import('./pyodide-kernel').createPyodideKernel,
      canInterruptInPlace: () => false,
    });
    expect(created[0]!.options.mountDrive).toBe(false);
    host.stop();
  });

  it('answers comm_info_request on shell and relays input_reply without blocking behind execute', async () => {
    const { createKernel, created } = makeFakeFactory();
    const events: SentEvent[] = [];
    let releaseExecute!: () => void;

    const host = startPyodideHostKernel({
      id: 'k-py-io',
      createKernel:
        createKernel as unknown as typeof import('./pyodide-kernel').createPyodideKernel,
      canInterruptInPlace: () => true,
    });
    host.onMessage((channel, msg) => events.push({ channel, msg: msg as KernelMessage.IMessage }));
    created[0]!.resolveReady();

    created[0]!.commInfoRequest.mockResolvedValueOnce({
      status: 'ok',
      comms: { 'comm-1': { target_name: 'jupyter.widget' } },
    });
    host.send(
      'shell',
      req('shell', 'comm_info_request', { target_name: 'jupyter.widget' }, 'ci-1'),
    );
    await vi.waitFor(() =>
      expect(events.some(e => e.msg.header.msg_type === 'comm_info_reply')).toBe(true),
    );
    const commReply = events.find(e => e.msg.header.msg_type === 'comm_info_reply')!;
    expect(commReply.channel).toBe('shell');
    expect(commReply.msg.content).toEqual({
      status: 'ok',
      comms: { 'comm-1': { target_name: 'jupyter.widget' } },
    });

    // Block an execute_request in flight and verify input_reply bypasses the serial queue.
    created[0]!.handleMessage.mockImplementationOnce(
      () => new Promise<void>(resolve => (releaseExecute = resolve)),
    );
    host.send('shell', req('shell', 'execute_request', { code: 'input("Name: ")' }, 'exec-1'));
    await vi.waitFor(() => expect(releaseExecute).toBeDefined());

    host.send('stdin', req('stdin', 'input_reply', { status: 'ok', value: 'Ganymede' }, 'in-1'));
    expect(created[0]!.inputReply).toHaveBeenCalledWith({ status: 'ok', value: 'Ganymede' });
    releaseExecute();
    host.stop();
  });

  it('handles interrupt_request in place when isolated and restarts in place when non-isolated', async () => {
    // 1. Cross-origin isolated: in-place interrupt, same kernel survives.
    const iso = makeFakeFactory({ canInterrupt: true });
    const isoEvents: SentEvent[] = [];
    const isoHost = startPyodideHostKernel({
      id: 'k-iso',
      createKernel:
        iso.createKernel as unknown as typeof import('./pyodide-kernel').createPyodideKernel,
      canInterruptInPlace: () => true,
    });
    isoHost.onMessage((c, m) => isoEvents.push({ channel: c, msg: m as KernelMessage.IMessage }));
    iso.created[0]!.resolveReady();

    isoHost.send('control', req('control', 'interrupt_request', {}, 'int-iso'));
    expect(iso.created[0]!.interrupt).toHaveBeenCalledOnce();
    expect(iso.created).toHaveLength(1);
    expect(
      isoEvents.some(
        e =>
          e.channel === 'control' &&
          e.msg.header.msg_type === 'interrupt_reply' &&
          (e.msg.content as { status?: string }).status === 'ok',
      ),
    ).toBe(true);
    isoHost.stop();

    // 2. Non-isolated fallback: aborts in-flight execute, emits restarting + reason, spawns replacement.
    const nonIso = makeFakeFactory({ canInterrupt: false });
    const nonIsoEvents: SentEvent[] = [];
    const nonIsoHost = startPyodideHostKernel({
      id: 'k-noniso',
      createKernel:
        nonIso.createKernel as unknown as typeof import('./pyodide-kernel').createPyodideKernel,
      canInterruptInPlace: () => false,
    });
    nonIsoHost.onMessage((c, m) =>
      nonIsoEvents.push({ channel: c, msg: m as KernelMessage.IMessage }),
    );
    nonIso.created[0]!.resolveReady();
    nonIso.created[0]!.handleMessage.mockImplementationOnce(() => new Promise<void>(() => {}));

    nonIsoHost.send(
      'shell',
      req('shell', 'execute_request', { code: 'while True: pass' }, 'loop-1'),
    );
    await vi.waitFor(() => expect(nonIso.created[0]!.handleMessage).toHaveBeenCalledOnce());

    nonIsoHost.send('control', req('control', 'interrupt_request', {}, 'int-noniso'));
    expect(nonIso.created[0]!.terminateWorker).toHaveBeenCalledOnce();
    expect(nonIso.created[0]!.dispose).toHaveBeenCalledOnce();
    expect(nonIso.created).toHaveLength(2);

    // Aborted the active execute_request and broadcast restarting with UNISOLATED_INTERRUPT_REASON.
    expect(
      nonIsoEvents.some(
        e =>
          e.channel === 'shell' &&
          e.msg.header.msg_type === 'execute_reply' &&
          (e.msg.parent_header as { msg_id?: string }).msg_id === 'loop-1' &&
          (e.msg.content as { status?: string }).status === 'abort',
      ),
    ).toBe(true);
    expect(
      nonIsoEvents.some(
        e =>
          e.channel === 'iopub' &&
          e.msg.header.msg_type === 'status' &&
          (e.msg.content as { execution_state?: string; reason?: string }).execution_state ===
            'restarting' &&
          (e.msg.content as { execution_state?: string; reason?: string }).reason ===
            UNISOLATED_INTERRUPT_REASON,
      ),
    ).toBe(true);
    expect(
      nonIsoEvents.some(
        e => e.channel === 'control' && e.msg.header.msg_type === 'interrupt_reply',
      ),
    ).toBe(true);

    // Replacement kernel becomes ready and emits idle.
    nonIso.created[1]!.resolveReady();
    await vi.waitFor(() =>
      expect(
        nonIsoEvents.some(
          e =>
            e.channel === 'iopub' &&
            e.msg.header.msg_type === 'status' &&
            Object.keys(e.msg.parent_header).length === 0 &&
            (e.msg.content as { execution_state?: string }).execution_state === 'idle',
        ),
      ).toBe(true),
    );
    nonIsoHost.stop();
  });

  it('answers shutdown_request, disposes the kernel, and resolves closed; reports unexpected boot failure', async () => {
    const ok = makeFakeFactory();
    const okEvents: SentEvent[] = [];
    const okHost = startPyodideHostKernel({
      id: 'k-shut',
      createKernel:
        ok.createKernel as unknown as typeof import('./pyodide-kernel').createPyodideKernel,
      canInterruptInPlace: () => true,
    });
    okHost.onMessage((c, m) => okEvents.push({ channel: c, msg: m as KernelMessage.IMessage }));
    okHost.send('control', req('control', 'shutdown_request', { restart: true }, 'sd-1'));
    await okHost.closed;
    expect(ok.created[0]!.terminateWorker).toHaveBeenCalledOnce();
    expect(ok.created[0]!.dispose).toHaveBeenCalledOnce();
    expect(
      okEvents.some(
        e =>
          e.channel === 'control' &&
          e.msg.header.msg_type === 'shutdown_reply' &&
          (e.msg.content as { restart?: boolean }).restart === true,
      ),
    ).toBe(true);

    // Unexpected startup failure resolves `closed` so the host reports the kernel dead.
    const fail = makeFakeFactory();
    const failHost = startPyodideHostKernel({
      id: 'k-fail',
      createKernel:
        fail.createKernel as unknown as typeof import('./pyodide-kernel').createPyodideKernel,
      canInterruptInPlace: () => true,
    });
    fail.created[0]!.rejectReady(new Error('wasm failed'));
    await failHost.closed;
    expect(fail.created[0]!.dispose).toHaveBeenCalledOnce();
  });
});
