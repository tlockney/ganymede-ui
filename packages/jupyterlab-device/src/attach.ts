/**
 * Follows one notebook's kernel: answers `connectDevice` for the kernel
 * connection the notebook has now, and moves to the next one when the
 * kernel changes (a restart into a new kernel, a kernel switch, a shut
 * down). Each connection has its own `clientId`, the session id its
 * execute requests carry, so `answerDevice` answers only cells this
 * notebook in this page ran: another tab, another notebook on the same
 * kernel, or a run through the REST API gets no answer here.
 *
 * Typed against the few members it uses, so the tests need no JupyterLab.
 */
import type { DeviceAnswerer, KernelConnectionLike } from '@tlockney/ganymede-device/frontend';

/** The part of JupyterLab's `ISessionContext` this uses. */
export interface SessionContextLike {
  readonly session: { readonly kernel: KernelConnectionLike | null } | null;
  readonly kernelChanged: {
    connect(slot: () => void): unknown;
    disconnect(slot: () => void): unknown;
  };
}

export interface Attached {
  readonly isDisposed: boolean;
  dispose(): void;
}

/** Answers the session's kernel with `answer`, following it as it changes, until disposed. */
export function attachDevice(
  session: SessionContextLike,
  answer: (kernel: KernelConnectionLike) => DeviceAnswerer,
): Attached {
  let kernel: KernelConnectionLike | null = null;
  let answerer: DeviceAnswerer | undefined;
  let disposed = false;
  const update = () => {
    const next = session.session?.kernel ?? null;
    if (next === kernel) return;
    answerer?.dispose();
    answerer = undefined;
    kernel = next;
    if (kernel) answerer = answer(kernel);
  };
  update();
  session.kernelChanged.connect(update);
  return {
    get isDisposed() {
      return disposed;
    },
    dispose() {
      if (disposed) return;
      disposed = true;
      session.kernelChanged.disconnect(update);
      answerer?.dispose();
      answerer = undefined;
      kernel = null;
    },
  };
}
