// Tools that let a Pi Durable agent work on the notebook a person has open.
//
// They go through the same objects the app already uses: the notebook's
// shared model (so edits show in the open notebook at once and the app's
// saver stays the only writer), the notebook's kernel connection, the
// backend's contents manager for workspace files, and the server's terminals
// manager when available (#123, #249). Nothing here knows which backend is
// behind them, so the tools work the same against Ganymede, the in-page
// kernels or any Jupyter server.

import type { Contents, Kernel, KernelMessage, Terminal } from '@jupyterlab/services';
import type { ISharedNotebook } from '@jupyter/ydoc';
import { int, obj, oneOf, opt, str } from '@earendil-works/pi-schema';
import {
  defineExtension,
  defineTool,
  hook,
  section,
  ToolTask,
  type Extension,
} from '@earendil-works/pi-durable';
import { AGENT_CELL_METADATA_KEY } from './settings';
import type { ApprovalDecision, CellEditOp, EditDecision } from './types';

/** Proposal passed to `NotebookTarget.proposeEdit` before mutating a cell. */
export interface ProposedEditRequest {
  op: CellEditOp;
  index: number;
  cellId?: string;
  cellType: 'code' | 'markdown';
  originalSource?: string;
  proposedSource?: string;
}

/** What the tools act on. Getters, so they follow the notebook the person has open now. */
export interface NotebookTarget {
  notebook(): ISharedNotebook | undefined;
  kernel(): Kernel.IKernelConnection | null | undefined;
  /** Workspace contents manager for `file_list`, `file_read`, and `file_write`. */
  contents?(): Contents.IManager | null | undefined;
  /** Server terminal manager for `shell_run` (absent on browser-only backends). */
  terminals?(): Terminal.IManager | null | undefined;
  /** Relative folder of the open notebook ('' for workspace root). */
  cwd?(): string | undefined;
  /**
   * Optional proposal gate for `notebook_edit` (#249). When supplied, edits
   * wait for user Accept / Reject before mutating the notebook; when omitted,
   * edits apply immediately.
   */
  proposeEdit?(edit: ProposedEditRequest, signal?: AbortSignal): Promise<EditDecision>;
  /** Optional notification after a cell edit commits, so UIs can refresh attribution marks. */
  onNotebookMutated?(): void;
}

/** Return value accepted from an `Approve` callback (boolean kept for compatibility). */
export type ApproveResult = boolean | ApprovalDecision;

/**
 * Asked before a tool that runs code or shell commands. Resolves true /
 * `'allow_once'` / `'allow_session'` to run it. Runs before the call's intent
 * is stored, so after a crash the question is asked again.
 */
export type Approve = (
  call: {
    name: string;
    arguments: Record<string, unknown>;
  },
  signal?: AbortSignal,
) => Promise<ApproveResult>;

/** Shared per-session approval state, owned by the session controller when present. */
export interface SessionApprovalPolicy {
  isAllowed(): boolean;
  allowSession(): void;
}

export interface NotebookExtensionOptions {
  sessionPolicy?: SessionApprovalPolicy;
  /** Default shell timeout in ms (override in tests). */
  shellTimeoutMs?: number;
}

/** Tools that execute code or shell commands and so need approval. */
export const RUNS_CODE: ReadonlySet<string> = new Set(['kernel_execute', 'shell_run']);

const MAX_TEXT = 4000;
const MAX_FILE_CHARS = 64 * 1024;
const MAX_LIST_ENTRIES = 200;
const DEFAULT_SHELL_TIMEOUT_MS = 30_000;
const MAX_SHELL_TIMEOUT_MS = 120_000;

// Built via character codes so eslint `no-control-regex` stays clean.
const ESC = String.fromCharCode(27);
const BEL = String.fromCharCode(7);
const ANSI_ESCAPE = new RegExp(
  `${ESC}\\[[0-?]*[ -/]*[@-~]|${ESC}\\][^${BEL}${ESC}]*(?:${BEL}|${ESC}\\\\)|\\r`,
  'g',
);

function clip(text: string, limit = MAX_TEXT): string {
  return text.length > limit
    ? `${text.slice(0, limit)}\n[... ${text.length - limit} more characters]`
    : text;
}

function text(value: string) {
  return { output: [{ type: 'text' as const, text: value }] };
}

function fail(message: string) {
  return { ...text(message), isError: true };
}

function errorMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/** Strip ANSI escape sequences and carriage returns from PTY terminal output. */
export function stripAnsi(raw: string): string {
  return raw.replace(ANSI_ESCAPE, '');
}

/**
 * Validates and normalizes a workspace-relative path for Contents API calls.
 * Rejects path traversal (`..`), absolute paths (`/`, `~`, Windows drive),
 * backslashes, and null bytes.
 */
export function resolveWorkspacePath(
  raw: string | undefined,
  options: { allowEmpty?: boolean } = {},
): { ok: true; path: string } | { ok: false; error: string } {
  const input = (raw ?? '').trim();
  if (input.includes('\0')) {
    return { ok: false, error: 'Path contains an invalid null character.' };
  }
  if (input.includes('\\')) {
    return { ok: false, error: 'Use forward slashes ("/") in workspace paths.' };
  }
  if (input.startsWith('/') || input.startsWith('~') || /^[A-Za-z]:/.test(input)) {
    return {
      ok: false,
      error: 'Absolute paths are not allowed; use a path relative to the workspace.',
    };
  }
  const parts: string[] = [];
  for (const segment of input.split('/')) {
    if (segment === '' || segment === '.') continue;
    if (segment === '..') {
      return { ok: false, error: 'Path traversal ("..") outside the workspace is not allowed.' };
    }
    parts.push(segment);
  }
  const normalized = parts.join('/');
  if (!normalized && !options.allowEmpty) {
    return { ok: false, error: 'Path must name a file inside the workspace.' };
  }
  return { ok: true, path: normalized };
}

function formatSize(bytes: number | undefined): string {
  if (typeof bytes !== 'number' || !Number.isFinite(bytes) || bytes < 0) return '';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

/** One output, as text the model can read. Rich outputs are named, not inlined. */
export function outputText(output: Record<string, unknown>): string {
  switch (output.output_type) {
    case 'stream':
      return joinSource(output.text);
    case 'error':
      return `${String(output.ename)}: ${String(output.evalue)}`;
    case 'execute_result':
    case 'display_data': {
      const data = (output.data ?? {}) as Record<string, unknown>;
      if ('text/plain' in data) return joinSource(data['text/plain']);
      return `[${Object.keys(data).join(', ')}]`;
    }
    default:
      return '';
  }
}

function joinSource(value: unknown): string {
  return Array.isArray(value) ? value.join('') : String(value ?? '');
}

function describeNotebook(notebook: ISharedNotebook): string {
  if (notebook.cells.length === 0) return 'The notebook has no cells.';
  return notebook.cells
    .map((cell, index) => {
      const head = `--- cell ${index} (${cell.cell_type}) ---`;
      const outputs =
        cell.cell_type === 'code'
          ? (cell.toJSON().outputs as Record<string, unknown>[] | undefined)
              ?.map(outputText)
              .filter(Boolean)
              .join('')
          : '';
      return [head, cell.getSource(), outputs ? `[output]\n${outputs}` : '']
        .filter(Boolean)
        .join('\n');
    })
    .join('\n');
}

function markAgentCell(cell: unknown): void {
  const maybe = cell as { setMetadata?: (key: string, value: unknown) => void } | undefined;
  maybe?.setMetadata?.(AGENT_CELL_METADATA_KEY, true);
}

/** Runs `code` and collects what the kernel prints, as a person would see it. */
export async function execute(
  kernel: Kernel.IKernelConnection,
  code: string,
  signal?: AbortSignal,
): Promise<{ ok: boolean; text: string }> {
  if (signal?.aborted) {
    return { ok: false, text: 'Execution aborted.' };
  }
  const parts: string[] = [];
  const future = kernel.requestExecute({ code, store_history: false, stop_on_error: true });
  future.onIOPub = (msg: KernelMessage.IIOPubMessage) => {
    const type = msg.header.msg_type;
    if (
      type === 'stream' ||
      type === 'error' ||
      type === 'execute_result' ||
      type === 'display_data'
    ) {
      parts.push(outputText({ output_type: type, ...(msg.content as Record<string, unknown>) }));
    }
  };
  if (!signal) {
    const reply = await future.done;
    return { ok: reply.content.status === 'ok', text: parts.join('') };
  }
  let onAbort: (() => void) | undefined;
  const aborted = new Promise<never>((_resolve, reject) => {
    onAbort = () => {
      void kernel.interrupt?.().catch(() => {});
      reject(new Error('Execution aborted.'));
    };
    signal.addEventListener('abort', onAbort, { once: true });
  });
  try {
    const reply = await Promise.race([future.done, aborted]);
    return { ok: reply.content.status === 'ok', text: parts.join('') };
  } catch (err) {
    return { ok: false, text: parts.join('') || errorMessage(err) };
  } finally {
    if (onAbort) signal.removeEventListener('abort', onAbort);
  }
}

export interface ShellRunOptions {
  cwd?: string;
  timeoutMs?: number;
  signal?: AbortSignal;
}

export interface ShellRunResult {
  ok: boolean;
  exitCode?: number;
  text: string;
}

/**
 * Runs one shell command in an ephemeral Jupyter terminal session via
 * `@jupyterlab/services` `Terminal.IManager`, captures its output between
 * echo-proof start/end markers, clips it, and disposes the terminal cleanly.
 */
export async function runShellCommand(
  terminals: Terminal.IManager,
  command: string,
  options: ShellRunOptions = {},
): Promise<ShellRunResult> {
  if (options.signal?.aborted) {
    return { ok: false, text: 'Shell command aborted.' };
  }
  const timeoutMs = Math.min(
    Math.max(1000, options.timeoutMs ?? DEFAULT_SHELL_TIMEOUT_MS),
    MAX_SHELL_TIMEOUT_MS,
  );
  const startOpts = options.cwd ? { cwd: options.cwd } : undefined;
  const conn = await terminals.startNew(startOpts);

  const token = `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 8)}`;
  const startMark = `__GN_S_${token}__`;
  const endRegex = new RegExp(`__GN_E_${token}:(\\d+)__`);

  let raw = '';
  let timer: ReturnType<typeof setTimeout> | undefined;
  let settled = false;

  return new Promise<ShellRunResult>(resolve => {
    const finish = (result: ShellRunResult) => {
      if (settled) return;
      settled = true;
      if (timer) clearTimeout(timer);
      if (onAbort) options.signal?.removeEventListener('abort', onAbort);
      conn.messageReceived.disconnect(onMessage);
      void conn
        .shutdown()
        .catch(() => {})
        .finally(() => {
          if (!conn.isDisposed) conn.dispose();
        });
      resolve(result);
    };

    const extractBody = (clean: string, endIndex?: number): string => {
      const startIdx = clean.indexOf(startMark);
      if (startIdx < 0) return clean.trim();
      let bodyStart = startIdx + startMark.length;
      if (clean[bodyStart] === '\n') bodyStart += 1;
      const slice =
        endIndex === undefined ? clean.slice(bodyStart) : clean.slice(bodyStart, endIndex);
      return slice.replace(/\n$/, '');
    };

    const onMessage = (_sender: Terminal.ITerminalConnection, msg: Terminal.IMessage) => {
      if (settled) return;
      if (msg.type === 'disconnect') {
        const clean = stripAnsi(raw);
        const partial = extractBody(clean);
        finish({
          ok: false,
          text: partial ? `${partial}\n[Terminal disconnected]` : 'Terminal disconnected.',
        });
        return;
      }
      if (msg.type !== 'stdout' || !msg.content?.length) return;
      const chunk = msg.content.map(part => String(part ?? '')).join('');
      raw += chunk;
      const clean = stripAnsi(raw);
      const startIdx = clean.indexOf(startMark);
      if (startIdx < 0) return;
      const afterStart = clean.slice(startIdx + startMark.length);
      const match = endRegex.exec(afterStart);
      if (!match) return;
      const exitCode = Number(match[1]);
      const body = extractBody(clean, startIdx + startMark.length + match.index);
      finish({ ok: exitCode === 0, exitCode, text: body });
    };

    const onAbort = options.signal
      ? () => {
          try {
            conn.send({ type: 'stdin', content: ['\x03'] });
          } catch {
            // Terminal may already be closed.
          }
          const clean = stripAnsi(raw);
          const partial = extractBody(clean);
          finish({
            ok: false,
            text: partial ? `${partial}\n[Command aborted]` : 'Shell command aborted.',
          });
        }
      : undefined;

    if (onAbort && options.signal) {
      options.signal.addEventListener('abort', onAbort, { once: true });
    }

    timer = setTimeout(() => {
      try {
        conn.send({ type: 'stdin', content: ['\x03'] });
      } catch {
        // Ignore send errors on timeout.
      }
      const clean = stripAnsi(raw);
      const partial = extractBody(clean);
      finish({
        ok: false,
        text: partial
          ? `${partial}\n[Timed out after ${Math.round(timeoutMs / 1000)} s]`
          : `Shell command timed out after ${Math.round(timeoutMs / 1000)} s.`,
      });
    }, timeoutMs);

    conn.messageReceived.connect(onMessage);

    // Split the marker literals inside single quotes so PTY echo of the typed
    // command line never matches `startMark` or `endRegex`.
    const script =
      `printf '__GN_S_''${token}__\\n'; ` +
      `{ ${command}\n}; ` +
      `printf '\\n__GN_E_''${token}:%d__\\n' "$?"\n`;
    conn.send({ type: 'stdin', content: [script] });
  });
}

export function createNotebookExtension(
  target: NotebookTarget,
  approve: Approve,
  options: NotebookExtensionOptions = {},
): Extension {
  let localSessionAllowed = false;
  const sessionPolicy: SessionApprovalPolicy = options.sessionPolicy ?? {
    isAllowed: () => localSessionAllowed,
    allowSession: () => {
      localSessionAllowed = true;
    },
  };

  const read = defineTool({
    name: 'notebook_read',
    description:
      'Read the open notebook: every cell with its index, type, source and text outputs.',
    parameters: obj({}),
    replay: 'safe',
    execute: async () => {
      const notebook = target.notebook();
      if (!notebook) return fail('No notebook is open.');
      return text(clip(describeNotebook(notebook)));
    },
  });

  const edit = defineTool({
    name: 'notebook_edit',
    description:
      'Change the open notebook. "insert" adds a cell before `index` (use the cell count to append), ' +
      '"replace" sets the source of the cell at `index`, "delete" removes it.',
    parameters: obj({
      op: oneOf(['insert', 'replace', 'delete']),
      index: int({ minimum: 0 }),
      cell_type: opt(oneOf(['code', 'markdown'])),
      source: opt(str()),
    }),
    executionMode: 'sequential',
    execute: async (args, _api, context) => {
      let notebook = target.notebook();
      if (!notebook) return fail('No notebook is open.');
      const count = notebook.cells.length;
      if (args.op === 'insert') {
        if (args.index > count) {
          return fail(`index ${args.index} is past the end (${count} cells).`);
        }
      } else if (args.index >= count) {
        return fail(`No cell ${args.index} (${count} cells).`);
      }

      const existing = args.op === 'insert' ? undefined : notebook.cells[args.index];
      const cellType: 'code' | 'markdown' =
        args.op === 'insert'
          ? (args.cell_type ?? 'code')
          : existing?.cell_type === 'markdown'
            ? 'markdown'
            : 'code';

      if (target.proposeEdit) {
        const proposal: ProposedEditRequest = {
          op: args.op,
          index: args.index,
          ...(existing?.id ? { cellId: existing.id } : {}),
          cellType,
          ...(existing ? { originalSource: existing.getSource() } : {}),
          ...(args.op !== 'delete' ? { proposedSource: args.source ?? '' } : {}),
        };
        const decision = await target.proposeEdit(proposal, context.abortSignal);
        if (decision === 'reject') {
          return fail('The person rejected this proposed notebook edit.');
        }
        notebook = target.notebook();
        if (!notebook) return fail('The notebook was closed before the edit could be applied.');
      }

      if (args.op === 'insert') {
        const insertAt = Math.min(args.index, notebook.cells.length);
        const created = notebook.insertCell(insertAt, {
          cell_type: cellType,
          source: args.source ?? '',
          metadata: { [AGENT_CELL_METADATA_KEY]: true },
        });
        markAgentCell(created);
        target.onNotebookMutated?.();
        return text(`Inserted a ${cellType} cell at ${insertAt}.`);
      }

      // Resolve by id first if cells shifted while awaiting proposal review.
      let targetIndex = args.index;
      if (existing?.id) {
        const byId = notebook.cells.findIndex(c => c.id === existing.id);
        if (byId >= 0) targetIndex = byId;
      }
      if (targetIndex >= notebook.cells.length) {
        return fail(`No cell ${args.index} (${notebook.cells.length} cells).`);
      }

      if (args.op === 'replace') {
        const cell = notebook.cells[targetIndex]!;
        cell.setSource(args.source ?? '');
        markAgentCell(cell);
        target.onNotebookMutated?.();
        return text(`Replaced the source of cell ${targetIndex}.`);
      }

      notebook.deleteCell(targetIndex);
      target.onNotebookMutated?.();
      return text(`Deleted cell ${targetIndex}.`);
    },
  });

  const run = defineTool({
    name: 'kernel_execute',
    description:
      "Run code in the open notebook's kernel and return what it printed. " +
      'State persists between calls, as in the notebook.',
    parameters: obj({ code: str() }),
    executionMode: 'sequential',
    execute: async (args, _api, context) => {
      const kernel = target.kernel();
      if (!kernel) return fail('The notebook has no running kernel.');
      const result = await execute(kernel, args.code, context.abortSignal);
      return result.ok ? text(clip(result.text) || '(no output)') : fail(clip(result.text));
    },
  });

  const fileList = defineTool({
    name: 'file_list',
    description:
      'List files and folders in the workspace. Pass a path relative to the workspace root (empty string for root).',
    parameters: obj({ path: opt(str()) }),
    replay: 'safe',
    execute: async args => {
      const contents = target.contents?.();
      if (!contents) return fail('Workspace file access is not available.');
      const resolved = resolveWorkspacePath(args.path, { allowEmpty: true });
      if (!resolved.ok) return fail(resolved.error);
      try {
        const model = await contents.get(resolved.path, { type: 'directory', content: true });
        if (model.type !== 'directory' || !Array.isArray(model.content)) {
          return fail(`"${resolved.path || '/'}" is not a directory.`);
        }
        const entries = (model.content as Contents.IModel[]).slice().sort((a, b) => {
          if (a.type === 'directory' && b.type !== 'directory') return -1;
          if (a.type !== 'directory' && b.type === 'directory') return 1;
          return a.name.localeCompare(b.name);
        });
        if (entries.length === 0) {
          return text(`Directory "${resolved.path || '/'}" is empty.`);
        }
        const lines = entries.slice(0, MAX_LIST_ENTRIES).map(item => {
          const suffix = item.type === 'directory' ? '/' : '';
          const size = item.type === 'directory' ? '' : formatSize(item.size);
          const meta = size ? `${item.type}, ${size}` : item.type;
          return `${item.name}${suffix} (${meta})`;
        });
        if (entries.length > MAX_LIST_ENTRIES) {
          lines.push(`[... ${entries.length - MAX_LIST_ENTRIES} more entries]`);
        }
        return text(clip(lines.join('\n')));
      } catch (err) {
        return fail(`Could not list "${resolved.path || '/'}": ${errorMessage(err)}`);
      }
    },
  });

  const fileRead = defineTool({
    name: 'file_read',
    description:
      'Read a text or notebook file from the workspace (clipped at 64 KB). Path is relative to the workspace root.',
    parameters: obj({ path: str() }),
    replay: 'safe',
    outputLimits: { maxBytes: MAX_FILE_CHARS + 1024, maxLines: 10_000, retain: 'head' },
    execute: async args => {
      const contents = target.contents?.();
      if (!contents) return fail('Workspace file access is not available.');
      const resolved = resolveWorkspacePath(args.path);
      if (!resolved.ok) return fail(resolved.error);
      try {
        const model = await contents.get(resolved.path, { content: true });
        if (model.type === 'directory') {
          return fail(`"${resolved.path}" is a directory. Use file_list instead.`);
        }
        if (model.format === 'base64') {
          return fail(`"${resolved.path}" is a binary file and cannot be read as text.`);
        }
        const raw =
          model.type === 'notebook' || model.format === 'json'
            ? JSON.stringify(model.content, null, 2)
            : typeof model.content === 'string'
              ? model.content
              : String(model.content ?? '');
        return text(clip(raw, MAX_FILE_CHARS));
      } catch (err) {
        return fail(`Could not read "${resolved.path}": ${errorMessage(err)}`);
      }
    },
  });

  const fileWrite = defineTool({
    name: 'file_write',
    description:
      'Create or overwrite a text file in the workspace. Path is relative to the workspace root. Use notebook_edit for the open notebook.',
    parameters: obj({ path: str(), content: str() }),
    execute: async args => {
      const contents = target.contents?.();
      if (!contents) return fail('Workspace file access is not available.');
      const resolved = resolveWorkspacePath(args.path);
      if (!resolved.ok) return fail(resolved.error);
      try {
        if (resolved.path.endsWith('.ipynb')) {
          let parsed: unknown;
          try {
            parsed = JSON.parse(args.content);
          } catch (err) {
            return fail(`Invalid notebook JSON for "${resolved.path}": ${errorMessage(err)}`);
          }
          await contents.save(resolved.path, {
            type: 'notebook',
            format: 'json',
            content: parsed,
          });
        } else {
          await contents.save(resolved.path, {
            type: 'file',
            format: 'text',
            content: args.content,
          });
        }
        return text(`Wrote ${args.content.length} characters to ${resolved.path}.`);
      } catch (err) {
        return fail(`Could not write "${resolved.path}": ${errorMessage(err)}`);
      }
    },
  });

  const shellRun = defineTool({
    name: 'shell_run',
    description:
      'Run a shell command on the Ganymede server terminal and return its output (clipped to 4000 characters). ' +
      'Unavailable on browser-only backends without a server terminal.',
    parameters: obj({
      command: str(),
      timeout_ms: opt(int({ minimum: 1000, maximum: MAX_SHELL_TIMEOUT_MS })),
    }),
    executionMode: 'sequential',
    execute: async (args, _api, context) => {
      const terminals = target.terminals?.();
      if (!terminals || !terminals.isAvailable()) {
        return fail('Shell execution is not available on this backend (no server terminal).');
      }
      try {
        const result = await runShellCommand(terminals, args.command, {
          cwd: target.cwd?.(),
          timeoutMs: args.timeout_ms ?? options.shellTimeoutMs,
          signal: context.abortSignal,
        });
        const clipped = clip(result.text);
        if (result.ok) return text(clipped || '(no output)');
        const exitNote =
          result.exitCode !== undefined && result.exitCode !== 0
            ? `[exit code ${result.exitCode}]`
            : '';
        return fail([clipped, exitNote].filter(Boolean).join('\n') || 'Shell command failed.');
      } catch (err) {
        return fail(`Shell execution failed: ${errorMessage(err)}`);
      }
    },
  });

  return defineExtension({
    name: 'ganymede-notebook',
    tools: [read, edit, run, fileList, fileRead, fileWrite, shellRun],
    sections: [
      section(
        'preamble',
        () => {
          const cwd = target.cwd?.();
          const hasTerminals = !!target.terminals?.()?.isAvailable();
          const parts = [
            'You help with the Jupyter notebook the person has open in Ganymede.',
            'Read the notebook before changing it, keep edits small, and explain what you changed.',
            cwd ? `The open notebook is in folder "${cwd}".` : undefined,
            hasTerminals
              ? 'You can inspect workspace files and run shell commands (subject to user approval).'
              : 'You can inspect workspace files. Server shell terminals are not available on this backend.',
          ];
          return parts.filter(Boolean).join(' ');
        },
        { tag: false },
      ),
    ],
    hooks: [
      hook(ToolTask, {
        beforeTool: async (call, _api, context) => {
          if (!RUNS_CODE.has(call.name)) return undefined;
          if (call.name === 'shell_run') {
            const terminals = target.terminals?.();
            if (!terminals || !terminals.isAvailable()) {
              return {
                block: 'Shell execution is not available on this backend (no server terminal).',
              };
            }
          }
          if (sessionPolicy.isAllowed()) return undefined;
          const decision = await approve(
            { name: call.name, arguments: call.arguments as Record<string, unknown> },
            context.abortSignal,
          );
          if (decision === true || decision === 'allow_once') return undefined;
          if (decision === 'allow_session') {
            sessionPolicy.allowSession();
            return undefined;
          }
          return {
            block:
              call.name === 'shell_run'
                ? 'The person declined to run this shell command.'
                : 'The person declined to run this code.',
          };
        },
      }),
    ],
  });
}
