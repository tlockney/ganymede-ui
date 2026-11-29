// @vitest-environment node
import 'fake-indexeddb/auto';
import { YNotebook } from '@jupyter/ydoc';
import type { Kernel, KernelMessage } from '@jupyterlab/services';
import { createModels } from '@earendil-works/pi-ai/models';
import {
  fauxAssistantMessage,
  fauxProvider,
  fauxText,
  fauxToolCall,
} from '@earendil-works/pi-ai/providers/faux';
import { MemoryStorage } from '@earendil-works/pi-durable';
import { IndexedDbStorage } from '@earendil-works/pi-durable/storage/indexeddb';
import { describe, expect, it, vi } from 'vitest';
import { AgentSessionController, agentStorageName } from './controller';
import { AGENT_CELL_METADATA_KEY, DEFAULT_SETTINGS, type AgentSettings } from './settings';
import type { AgentSnapshot } from './types';

function call(name: string, args: Parameters<typeof fauxToolCall>[1]) {
  return fauxAssistantMessage(fauxToolCall(name, args), { stopReason: 'toolUse' });
}

function fakeKernel(options: { hang?: boolean } = {}) {
  const ran: string[] = [];
  const interrupted = vi.fn(async () => {});
  const kernel = {
    requestExecute(content: { code: string }) {
      ran.push(content.code);
      const future: {
        onIOPub?: (msg: KernelMessage.IIOPubMessage) => void;
        done: Promise<unknown>;
      } = {
        done: options.hang
          ? new Promise(() => {})
          : Promise.resolve().then(() => {
              future.onIOPub?.({
                header: { msg_type: 'stream' },
                content: { name: 'stdout', text: `ran: ${content.code}\n` },
              } as unknown as KernelMessage.IIOPubMessage);
              return { content: { status: 'ok' } };
            }),
      };
      return future;
    },
    interrupt: interrupted,
  };
  return { kernel: kernel as unknown as Kernel.IKernelConnection, ran, interrupted };
}

function settingsHarness(initial: Partial<AgentSettings> = {}) {
  let current: AgentSettings = { ...DEFAULT_SETTINGS, enabled: true, ...initial };
  const listeners = new Set<() => void>();
  return {
    source: {
      load: () => current,
      onChange: (fn: () => void) => {
        listeners.add(fn);
        return () => listeners.delete(fn);
      },
    },
    update(patch: Partial<AgentSettings>) {
      current = { ...current, ...patch };
      for (const fn of [...listeners]) fn();
    },
  };
}

function fauxEnv() {
  const faux = fauxProvider();
  const models = createModels();
  models.setProvider(faux.provider);
  const model = faux.getModel();
  return {
    faux,
    createModels: () => models,
    modelRef: () => ({ provider: model.provider, modelId: model.id }),
  };
}

describe('AgentSessionController', () => {
  it('produces deterministic short IndexedDB names per storage key', () => {
    const a = agentStorageName('ganymede:moons/Io.ipynb');
    const b = agentStorageName('ganymede:moons/Europa.ipynb');
    expect(a).toMatch(/^ganymede-agent:[0-9a-f]{16}$/);
    expect(a).toBe(agentStorageName('ganymede:moons/Io.ipynb'));
    expect(a).not.toBe(b);
  });

  it('stays idle without opening storage while disabled, then opens when enabled in Settings', async () => {
    const notebook = YNotebook.create();
    const { faux, createModels: buildModels, modelRef } = fauxEnv();
    const openStorage = vi.fn(async () => new MemoryStorage());
    const settings = settingsHarness({ enabled: false });

    const controller = new AgentSessionController({
      storageKey: 'test:disabled',
      target: { notebook: () => notebook, kernel: () => null },
      openStorage,
      createModels: buildModels,
      modelRef,
      settingsSource: settings.source,
    });

    expect(controller.snapshot.enabled).toBe(false);
    await controller.ready();
    expect(openStorage).not.toHaveBeenCalled();

    await controller.send('Hello');
    expect(controller.snapshot.status).toBe('error');
    expect(controller.snapshot.error).toMatch(/Settings/i);

    // Turning on in Settings opens the session and clears the error.
    faux.setResponses([fauxAssistantMessage(fauxText('Hello back!'))]);
    settings.update({ enabled: true });
    await expect.poll(() => openStorage.mock.calls.length).toBe(1);
    expect(controller.snapshot.enabled).toBe(true);

    await controller.send('Hi');
    await expect
      .poll(() => controller.snapshot.status === 'idle' && controller.snapshot.messages.length >= 2)
      .toBe(true);
    expect(controller.snapshot.messages.map(m => [m.role, m.text])).toEqual([
      ['user', 'Hi'],
      ['assistant', 'Hello back!'],
    ]);

    // Turning back off tears down and clears snapshot messages.
    settings.update({ enabled: false });
    await expect.poll(() => controller.snapshot.enabled).toBe(false);
    expect(controller.snapshot.messages).toEqual([]);
    await controller.dispose();
  });

  it('handles edit proposals (accept & reject) and per-session approvals', async () => {
    const notebook = YNotebook.create();
    notebook.insertCell(0, { cell_type: 'code', source: 'const x = 1;' });
    const { kernel, ran } = fakeKernel();
    const { faux, createModels: buildModels, modelRef } = fauxEnv();
    const settings = settingsHarness({ enabled: true });

    faux.setResponses([
      call('notebook_edit', { op: 'replace', index: 0, source: 'const x = 42;' }),
      call('notebook_edit', { op: 'delete', index: 0 }),
      call('kernel_execute', { code: 'console.log(x)' }),
      call('kernel_execute', { code: 'console.log(x + 1)' }),
      fauxAssistantMessage(fauxText('Updated x and ran both cells.')),
    ]);

    const seen: AgentSnapshot[] = [];
    const controller = new AgentSessionController({
      storageKey: 'test:proposals-approvals',
      target: { notebook: () => notebook, kernel: () => kernel },
      openStorage: async () => new MemoryStorage(),
      createModels: buildModels,
      modelRef,
      settingsSource: settings.source,
    });
    controller.subscribe(snap => seen.push(snap));

    await controller.send('Update x to 42 and run it');

    // First edit proposal: accept replace.
    await expect.poll(() => controller.snapshot.pendingEdits.length).toBe(1);
    const edit1 = controller.snapshot.pendingEdits[0]!;
    expect(edit1).toMatchObject({
      op: 'replace',
      index: 0,
      originalSource: 'const x = 1;',
      proposedSource: 'const x = 42;',
    });
    expect(notebook.cells[0]!.getSource()).toBe('const x = 1;');
    expect(controller.resolveEdit(edit1.id, 'accept')).toBe(true);

    // Second edit proposal: reject delete.
    await expect.poll(() => controller.snapshot.pendingEdits.length).toBe(1);
    const edit2 = controller.snapshot.pendingEdits[0]!;
    expect(edit2.op).toBe('delete');
    expect(controller.resolveEdit(edit2.id, 'reject')).toBe(true);

    // First kernel_execute prompts; allow_session lets the second run without prompting!
    await expect.poll(() => controller.snapshot.pendingApproval !== null).toBe(true);
    const approval = controller.snapshot.pendingApproval!;
    expect(approval.toolName).toBe('kernel_execute');
    expect(approval.summary).toBe('console.log(x)');
    expect(controller.resolveApproval(approval.id, 'allow_session')).toBe(true);
    expect(controller.snapshot.sessionAllowed).toBe(true);

    await expect
      .poll(
        () =>
          controller.snapshot.status === 'idle' &&
          controller.snapshot.messages.at(-1)?.text === 'Updated x and ran both cells.',
      )
      .toBe(true);

    expect(notebook.cells).toHaveLength(1);
    expect(notebook.cells[0]!.getSource()).toBe('const x = 42;');
    expect(notebook.cells[0]!.getMetadata(AGENT_CELL_METADATA_KEY)).toBe(true);
    expect(ran).toEqual(['console.log(x)', 'console.log(x + 1)']);
    expect(seen.length).toBeGreaterThan(0);

    // Reset clears transcript and per-session approval.
    await controller.reset();
    expect(controller.snapshot.messages).toEqual([]);
    expect(controller.snapshot.sessionAllowed).toBe(false);
    expect(controller.snapshot.status).toBe('idle');

    await controller.dispose();
  });

  it('aborts an active run and clears pending approval on stop()', async () => {
    const notebook = YNotebook.create();
    const { kernel, ran } = fakeKernel();
    const { faux, createModels: buildModels, modelRef } = fauxEnv();
    const settings = settingsHarness({ enabled: true });

    faux.setResponses([
      call('kernel_execute', { code: 'slow()' }),
      fauxAssistantMessage(fauxText('Never reached')),
    ]);

    const controller = new AgentSessionController({
      storageKey: 'test:stop',
      target: { notebook: () => notebook, kernel: () => kernel },
      openStorage: async () => new MemoryStorage(),
      createModels: buildModels,
      modelRef,
      settingsSource: settings.source,
    });

    await controller.send('Run slow');
    await expect.poll(() => controller.snapshot.pendingApproval !== null).toBe(true);
    await controller.stop();

    await expect.poll(() => controller.snapshot.status).toBe('idle');
    expect(controller.snapshot.pendingApproval).toBeNull();
    expect(controller.snapshot.error).toBeUndefined();
    expect(ran).toEqual([]);
    await controller.dispose();
  });

  it('resumes an interrupted run from IndexedDB when reopened', async () => {
    const dbName = `ganymede-agent-test-${Math.random().toString(36).slice(2)}`;
    const notebook = YNotebook.create();
    notebook.insertCell(0, { cell_type: 'code', source: 'const x = 1;' });
    const stuck = fakeKernel({ hang: true });
    const env1 = fauxEnv();
    env1.faux.setResponses([
      call('notebook_edit', { op: 'insert', index: 1, source: 'slow()' }),
      call('kernel_execute', { code: 'slow()' }),
    ]);

    const first = new AgentSessionController({
      storageKey: dbName,
      target: { notebook: () => notebook, kernel: () => stuck.kernel },
      openStorage: () => IndexedDbStorage.open(dbName),
      createModels: env1.createModels,
      modelRef: env1.modelRef,
      settingsSource: settingsHarness({ enabled: true }).source,
      proposeEdits: false,
    });

    await first.send('Insert and run slow');
    await expect.poll(() => first.snapshot.pendingApproval !== null).toBe(true);
    first.resolveApproval(first.snapshot.pendingApproval!.id, 'allow_once');
    await expect.poll(() => stuck.ran.length).toBe(1);
    // Drop `first` without disposing (simulates a page crash mid-execution).

    const env2 = fauxEnv();
    env2.faux.setResponses([fauxAssistantMessage(fauxText('Recovered after reload.'))]);
    const fresh = fakeKernel();
    const second = new AgentSessionController({
      storageKey: dbName,
      target: { notebook: () => notebook, kernel: () => fresh.kernel },
      openStorage: () => IndexedDbStorage.open(dbName),
      createModels: env2.createModels,
      modelRef: env2.modelRef,
      settingsSource: settingsHarness({ enabled: true }).source,
      proposeEdits: false,
    });

    await second.ready();
    await expect
      .poll(
        () =>
          second.snapshot.status === 'idle' &&
          second.snapshot.messages.some(m => m.text === 'Recovered after reload.'),
      )
      .toBe(true);

    // Non-replay-safe kernel_execute was NOT re-run; its interrupted tool result was recorded.
    expect(fresh.ran).toEqual([]);
    const toolCalls = second.snapshot.messages.flatMap(m => m.toolCalls ?? []);
    const kernelCall = toolCalls.find(tc => tc.name === 'kernel_execute');
    expect(kernelCall?.isError).toBe(true);
    expect(kernelCall?.output).toMatch(/interrupt/i);
    await second.dispose();
  });
});
