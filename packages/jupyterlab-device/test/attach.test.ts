// attachDevice follows a notebook's kernel: one answerer for the kernel it
// has now, replaced when the kernel changes, gone when disposed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { DeviceAnswerer, KernelConnectionLike } from '@tlockney/ganymede-device/frontend';
import { attachDevice, type SessionContextLike } from '../src/attach.ts';

function fakeKernel(clientId: string): KernelConnectionLike {
  return {
    clientId,
    registerCommTarget() {},
    removeCommTarget() {},
    createComm() {
      throw new Error('not used');
    },
  };
}

function fakeSession(kernel: KernelConnectionLike | null) {
  const slots = new Set<() => void>();
  const session = {
    session: kernel ? { kernel } : null,
    kernelChanged: {
      connect: (slot: () => void) => slots.add(slot),
      disconnect: (slot: () => void) => slots.delete(slot),
    },
  } satisfies SessionContextLike;
  const change = (next: KernelConnectionLike | null) => {
    session.session = next ? { kernel: next } : null;
    for (const slot of slots) slot();
  };
  return { session, change, slots };
}

function recorder() {
  const log: string[] = [];
  const answer = (kernel: KernelConnectionLike): DeviceAnswerer => {
    log.push(`answer ${kernel.clientId}`);
    return {
      pending: 0,
      dispose: () => log.push(`dispose ${kernel.clientId}`),
    };
  };
  return { log, answer };
}

test('answers the kernel the notebook has, and moves with it', () => {
  const { session, change } = fakeSession(fakeKernel('a'));
  const { log, answer } = recorder();
  attachDevice(session, answer);
  assert.deepEqual(log, ['answer a']);
  change(fakeKernel('b'));
  assert.deepEqual(log, ['answer a', 'dispose a', 'answer b']);
  // A change signal with the same kernel keeps its answerer.
  change(session.session!.kernel);
  assert.deepEqual(log, ['answer a', 'dispose a', 'answer b']);
  change(null);
  assert.deepEqual(log, ['answer a', 'dispose a', 'answer b', 'dispose b']);
});

test('waits for a kernel when the notebook has none yet', () => {
  const { session, change } = fakeSession(null);
  const { log, answer } = recorder();
  attachDevice(session, answer);
  assert.deepEqual(log, []);
  change(fakeKernel('a'));
  assert.deepEqual(log, ['answer a']);
});

test('dispose stops answering and following the kernel, once', () => {
  const { session, change, slots } = fakeSession(fakeKernel('a'));
  const { log, answer } = recorder();
  const attached = attachDevice(session, answer);
  attached.dispose();
  attached.dispose();
  assert.equal(attached.isDisposed, true);
  assert.equal(slots.size, 0);
  change(fakeKernel('b'));
  assert.deepEqual(log, ['answer a', 'dispose a']);
});
