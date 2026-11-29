// @vitest-environment node
import { YNotebook } from '@jupyter/ydoc';
import type { Contents, Kernel, KernelMessage, Terminal } from '@jupyterlab/services';
import { Signal } from '@lumino/signaling';
import { createModels } from '@earendil-works/pi-ai/models';
import {
  fauxAssistantMessage,
  fauxProvider,
  fauxText,
  fauxToolCall,
} from '@earendil-works/pi-ai/providers/faux';
import { MemoryStorage, ToolResultEntry } from '@earendil-works/pi-durable';
import { describe, expect, it, vi } from 'vitest';
import {
  openAgent,
  resolveWorkspacePath,
  runShellCommand,
  stripAnsi,
  type ApproveResult,
  type NotebookTarget,
  type ProposedEditRequest,
} from './index';
import { AGENT_CELL_METADATA_KEY } from './settings';
import type { EditDecision } from './types';

function call(name: string, args: Parameters<typeof fauxToolCall>[1]) {
  return fauxAssistantMessage(fauxToolCall(name, args), { stopReason: 'toolUse' });
}

function fakeKernel() {
  const ran: string[] = [];
  const kernel = {
    requestExecute(content: { code: string }) {
      ran.push(content.code);
      const future: {
        onIOPub?: (msg: KernelMessage.IIOPubMessage) => void;
        done: Promise<unknown>;
      } = {
        done: Promise.resolve().then(() => {
          future.onIOPub?.({
            header: { msg_type: 'stream' },
            content: { name: 'stdout', text: `out:${content.code}\n` },
          } as unknown as KernelMessage.IIOPubMessage);
          return { content: { status: 'ok' } };
        }),
      };
      return future;
    },
    interrupt: vi.fn(async () => {}),
  };
  return { kernel: kernel as unknown as Kernel.IKernelConnection, ran };
}

function fakeContents() {
  const files = new Map<string, Partial<Contents.IModel>>([
    [
      '',
      {
        name: '',
        path: '',
        type: 'directory',
        format: 'json',
        content: [
          { name: 'notes.txt', path: 'notes.txt', type: 'file', size: 120 },
          { name: 'data', path: 'data', type: 'directory' },
          { name: 'demo.ipynb', path: 'demo.ipynb', type: 'notebook', size: 2048 },
        ],
      },
    ],
    [
      'notes.txt',
      {
        name: 'notes.txt',
        path: 'notes.txt',
        type: 'file',
        format: 'text',
        content: 'hello world',
      },
    ],
    [
      'data/img.png',
      { name: 'img.png', path: 'data/img.png', type: 'file', format: 'base64', content: 'AAAA' },
    ],
    [
      'huge.txt',
      {
        name: 'huge.txt',
        path: 'huge.txt',
        type: 'file',
        format: 'text',
        content: 'x'.repeat(70 * 1024),
      },
    ],
  ]);

  const saved: { path: string; model: Partial<Contents.IModel> }[] = [];

  const contents = {
    async get(path: string, options?: Contents.IFetchOptions) {
      const hit = files.get(path);
      if (!hit) throw new Error(`No such file: ${path}`);
      if (options?.type === 'directory' && hit.type !== 'directory') {
        return { ...hit };
      }
      return hit;
    },
    async save(path: string, model: Partial<Contents.IModel>) {
      saved.push({ path, model });
      files.set(path, { name: path.split('/').pop() ?? path, path, ...model });
      return files.get(path)!;
    },
  };
  return { contents: contents as unknown as Contents.IManager, files, saved };
}

interface FakeTerminalBehavior {
  available?: boolean;
  onCommand?: (cmd: string, emit: (msg: Terminal.IMessage) => void, token: string) => void;
}

function fakeTerminals(behavior: FakeTerminalBehavior = {}) {
  const started: (Terminal.ITerminal.IOptions | undefined)[] = [];
  const shutdowns: string[] = [];
  const disposed: string[] = [];
  let seq = 0;

  const manager = {
    isAvailable: () => behavior.available ?? true,
    async startNew(options?: Terminal.ITerminal.IOptions) {
      started.push(options);
      const name = `term-${++seq}`;
      let isDisposed = false;
      const conn = {
        name,
        get isDisposed() {
          return isDisposed;
        },
        messageReceived: null as unknown as Signal<Terminal.ITerminalConnection, Terminal.IMessage>,
        send(msg: Terminal.IMessage) {
          if (msg.type !== 'stdin' || !msg.content?.[0]) return;
          const raw = String(msg.content[0]);
          const match = /__GN_S_''([a-z0-9]+)__/.exec(raw);
          if (!match) return;
          const token = match[1]!;
          const emit = (m: Terminal.IMessage) => {
            (conn.messageReceived as Signal<Terminal.ITerminalConnection, Terminal.IMessage>).emit(
              m,
            );
          };
          // Simulate PTY echoing the input command line with split quotes first.
          queueMicrotask(() => {
            emit({ type: 'stdout', content: [`$ ${raw}`] });
            if (behavior.onCommand) {
              behavior.onCommand(raw, emit, token);
            } else {
              emit({
                type: 'stdout',
                content: [`__GN_S_${token}__\n\x1b[32mok\x1b[0m\n__GN_E_${token}:0__\n`],
              });
            }
          });
        },
        async shutdown() {
          shutdowns.push(name);
        },
        dispose() {
          isDisposed = true;
          disposed.push(name);
        },
      };
      conn.messageReceived = new Signal(conn as unknown as Terminal.ITerminalConnection);
      return conn as unknown as Terminal.ITerminalConnection;
    },
  };

  return {
    terminals: manager as unknown as Terminal.IManager,
    started,
    shutdowns,
    disposed,
  };
}

async function runTools(
  responses: ReturnType<typeof fauxAssistantMessage>[],
  target: NotebookTarget,
  approve: (call: {
    name: string;
    arguments: Record<string, unknown>;
  }) => Promise<ApproveResult> = async () => true,
) {
  const faux = fauxProvider();
  const models = createModels();
  models.setProvider(faux.provider);
  const model = faux.getModel();
  faux.setResponses([...responses, fauxAssistantMessage(fauxText('Done.'))]);

  const { harness, root, context } = await openAgent({
    storage: new MemoryStorage(),
    models,
    model: { provider: model.provider, modelId: model.id },
    target,
    approve,
  });

  const settled = await (
    await root.submit({ type: 'input', content: 'go' }, context)
  ).wait(context);
  const page = await root.entries({ order: 'ascending' }, 100, undefined, context);
  const results = page.items
    .filter(entry => ToolResultEntry.is(entry))
    .map(entry => {
      const m = entry.model?.[0] as {
        toolName: string;
        isError: boolean;
        content: { text: string }[];
      };
      return { tool: m.toolName, error: m.isError, text: m.content[0]?.text ?? '' };
    });
  await harness.close(context);
  return { settled, results };
}

describe('resolveWorkspacePath & stripAnsi', () => {
  it('normalizes relative paths and rejects traversal or absolute paths', () => {
    expect(resolveWorkspacePath('', { allowEmpty: true })).toEqual({ ok: true, path: '' });
    expect(resolveWorkspacePath('.', { allowEmpty: true })).toEqual({ ok: true, path: '' });
    expect(resolveWorkspacePath('a/./b/')).toEqual({ ok: true, path: 'a/b' });
    expect(resolveWorkspacePath('')).toMatchObject({ ok: false });
    expect(resolveWorkspacePath('../secret.txt')).toMatchObject({ ok: false });
    expect(resolveWorkspacePath('a/../../b')).toMatchObject({ ok: false });
    expect(resolveWorkspacePath('/etc/passwd')).toMatchObject({ ok: false });
    expect(resolveWorkspacePath('~/file.txt')).toMatchObject({ ok: false });
    expect(resolveWorkspacePath('a\\b')).toMatchObject({ ok: false });
    expect(resolveWorkspacePath('a\0b')).toMatchObject({ ok: false });
    expect(resolveWorkspacePath('C:/windows')).toMatchObject({ ok: false });
  });

  it('strips ANSI CSI/OSC codes and carriage returns', () => {
    expect(stripAnsi('\x1b[31merr\x1b[0m\r\n\x1b]0;title\x07ok')).toBe('err\nok');
  });
});

describe('file tools over Contents.IManager', () => {
  it('lists directories, reads and clips files, writes text and rejects traversal', async () => {
    const notebook = YNotebook.create();
    const { contents, saved } = fakeContents();
    const { results } = await runTools(
      [
        call('file_list', { path: '' }),
        call('file_read', { path: 'notes.txt' }),
        call('file_read', { path: 'huge.txt' }),
        call('file_read', { path: 'data/img.png' }),
        call('file_read', { path: '../outside.txt' }),
        call('file_write', { path: 'out.txt', content: 'updated' }),
        call('file_write', { path: '../escape.txt', content: 'bad' }),
      ],
      { notebook: () => notebook, kernel: () => null, contents: () => contents },
    );

    expect(results[0]).toMatchObject({ tool: 'file_list', error: false });
    // Directories sorted before files.
    expect(results[0]!.text.split('\n')[0]).toContain('data/ (directory)');
    expect(results[0]!.text).toContain('notes.txt (file, 120 B)');

    expect(results[1]).toEqual({ tool: 'file_read', error: false, text: 'hello world' });
    expect(results[2]!.error).toBe(false);
    expect(results[2]!.text).toContain('more characters]');
    expect(results[3]).toMatchObject({ tool: 'file_read', error: true });
    expect(results[3]!.text).toContain('binary');
    expect(results[4]).toMatchObject({ tool: 'file_read', error: true });
    expect(results[4]!.text).toContain('..');

    expect(results[5]).toMatchObject({ tool: 'file_write', error: false });
    expect(saved).toEqual([
      { path: 'out.txt', model: { type: 'file', format: 'text', content: 'updated' } },
    ]);
    expect(results[6]).toMatchObject({ tool: 'file_write', error: true });
    expect(results[6]!.text).toContain('..');
  });
});

describe('shell_run and per-session approval', () => {
  it('runs commands via Terminal.IManager, strips ANSI, handles non-zero exit and disposes cleanly', async () => {
    const notebook = YNotebook.create();
    const { terminals, started, shutdowns, disposed } = fakeTerminals({
      onCommand: (raw, emit, token) => {
        if (raw.includes('fail-cmd')) {
          emit({ type: 'stdout', content: [`__GN_S_${token}__\nboom\n__GN_E_${token}:2__\n`] });
        } else {
          emit({
            type: 'stdout',
            content: [`__GN_S_${token}__\n\x1b[36mhello\x1b[0m\n__GN_E_${token}:0__\n`],
          });
        }
      },
    });
    const { kernel } = fakeKernel();
    const asked: string[] = [];

    const { results } = await runTools(
      [
        call('shell_run', { command: 'echo hello' }),
        call('shell_run', { command: 'fail-cmd' }),
        call('kernel_execute', { code: '1 + 1' }),
      ],
      {
        notebook: () => notebook,
        kernel: () => kernel,
        terminals: () => terminals,
        cwd: () => 'work',
      },
      async c => {
        asked.push(c.name);
        // Allow session on the first shell_run -> subsequent shell_run and kernel_execute skip prompt.
        return 'allow_session';
      },
    );

    expect(asked).toEqual(['shell_run']);
    expect(started).toEqual([{ cwd: 'work' }, { cwd: 'work' }]);
    expect(shutdowns).toEqual(['term-1', 'term-2']);
    expect(disposed).toEqual(['term-1', 'term-2']);
    expect(results[0]).toEqual({ tool: 'shell_run', error: false, text: 'hello' });
    expect(results[1]).toMatchObject({ tool: 'shell_run', error: true });
    expect(results[1]!.text).toContain('boom');
    expect(results[1]!.text).toContain('[exit code 2]');
    expect(results[2]).toEqual({ tool: 'kernel_execute', error: false, text: 'out:1 + 1\n' });
  });

  it('re-prompts on allow_once and blocks without starting a terminal on deny', async () => {
    const notebook = YNotebook.create();
    const { terminals, started } = fakeTerminals();
    const decisions: ApproveResult[] = ['allow_once', 'deny'];
    const asked: string[] = [];

    const { results } = await runTools(
      [call('shell_run', { command: 'pwd' }), call('shell_run', { command: 'rm -rf /' })],
      { notebook: () => notebook, kernel: () => null, terminals: () => terminals },
      async c => {
        asked.push(c.name);
        return decisions.shift() ?? 'deny';
      },
    );

    expect(asked).toEqual(['shell_run', 'shell_run']);
    expect(started).toHaveLength(1);
    expect(results[0]).toEqual({ tool: 'shell_run', error: false, text: 'ok' });
    expect(results[1]).toMatchObject({ tool: 'shell_run', error: true });
    expect(results[1]!.text).toContain('declined');
  });

  it('fails gracefully without prompting when terminals are unavailable', async () => {
    const notebook = YNotebook.create();
    const { terminals } = fakeTerminals({ available: false });
    const approve = vi.fn(async () => true);

    const { results } = await runTools(
      [call('shell_run', { command: 'ls' })],
      { notebook: () => notebook, kernel: () => null, terminals: () => terminals },
      approve,
    );

    expect(approve).not.toHaveBeenCalled();
    expect(results[0]).toMatchObject({ tool: 'shell_run', error: true });
    expect(results[0]!.text).toMatch(/not available/i);
  });

  it('aborts and disposes an in-flight shell command when signal aborts', async () => {
    const { terminals, shutdowns, disposed } = fakeTerminals({
      onCommand: () => {
        // Never emits end marker: stays running until abort.
      },
    });
    const abort = new AbortController();
    const promise = runShellCommand(terminals, 'sleep 60', { signal: abort.signal });
    await Promise.resolve();
    abort.abort();
    const res = await promise;
    expect(res.ok).toBe(false);
    expect(res.text).toContain('aborted');
    await vi.waitFor(() => expect(shutdowns).toEqual(['term-1']));
    expect(disposed).toEqual(['term-1']);
  });
});

describe('notebook_edit proposals and cell attribution metadata (#249)', () => {
  it('stages edits via proposeEdit, applies accepted ones with ganymede_agent metadata, and skips rejected ones', async () => {
    const notebook = YNotebook.create();
    notebook.insertCell(0, { cell_type: 'code', source: 'const a = 1;' });
    const proposals: ProposedEditRequest[] = [];
    const decisions: EditDecision[] = ['accept', 'reject', 'accept'];
    const mutated = vi.fn();

    const { results } = await runTools(
      [
        call('notebook_edit', { op: 'replace', index: 0, source: 'const a = 2;' }),
        call('notebook_edit', { op: 'delete', index: 0 }),
        call('notebook_edit', {
          op: 'insert',
          index: 1,
          cell_type: 'markdown',
          source: '## Summary',
        }),
      ],
      {
        notebook: () => notebook,
        kernel: () => null,
        proposeEdit: async edit => {
          proposals.push(edit);
          return decisions.shift() ?? 'reject';
        },
        onNotebookMutated: mutated,
      },
    );

    expect(proposals).toHaveLength(3);
    expect(proposals[0]).toMatchObject({
      op: 'replace',
      index: 0,
      originalSource: 'const a = 1;',
      proposedSource: 'const a = 2;',
    });
    expect(proposals[1]).toMatchObject({
      op: 'delete',
      index: 0,
      originalSource: 'const a = 2;',
    });
    expect(proposals[2]).toMatchObject({
      op: 'insert',
      index: 1,
      cellType: 'markdown',
      proposedSource: '## Summary',
    });

    expect(results[0]).toMatchObject({ tool: 'notebook_edit', error: false });
    expect(results[1]).toMatchObject({ tool: 'notebook_edit', error: true });
    expect(results[1]!.text).toContain('rejected');
    expect(results[2]).toMatchObject({ tool: 'notebook_edit', error: false });

    expect(notebook.cells.map(c => c.getSource())).toEqual(['const a = 2;', '## Summary']);
    expect(notebook.cells[0]!.getMetadata(AGENT_CELL_METADATA_KEY)).toBe(true);
    expect(notebook.cells[1]!.getMetadata(AGENT_CELL_METADATA_KEY)).toBe(true);
    expect(mutated).toHaveBeenCalledTimes(2);
  });
});
