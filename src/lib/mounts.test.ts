import { act, renderHook, waitFor } from '@testing-library/react';
import { ServerConnection } from '@jupyterlab/services';
import { describe, expect, it, vi } from 'vitest';
import {
  MOUNTS_EVENT_SCHEMA,
  applyMountEvent,
  defaultWritableDir,
  diffMounts,
  eventsSubscribeUrl,
  fetchMounts,
  parseMountEvent,
  useMounts,
  type MountEvent,
} from './mounts';

class FakeEventSocket {
  static instances: FakeEventSocket[] = [];
  readonly url: string;
  closed = false;
  readyState: number = WebSocket.CONNECTING;
  private listeners = new Map<string, Set<(ev: Event) => void>>();

  constructor(url: string) {
    this.url = url;
    FakeEventSocket.instances.push(this);
  }

  addEventListener(type: string, cb: (ev: Event) => void) {
    let set = this.listeners.get(type);
    if (!set) {
      set = new Set();
      this.listeners.set(type, set);
    }
    set.add(cb);
  }

  removeEventListener(type: string, cb: (ev: Event) => void) {
    this.listeners.get(type)?.delete(cb);
  }

  emitOpen() {
    this.readyState = WebSocket.OPEN;
    for (const cb of this.listeners.get('open') ?? []) cb(new Event('open'));
  }

  emitMessage(data: unknown) {
    const ev = { data } as MessageEvent;
    for (const cb of this.listeners.get('message') ?? []) cb(ev);
  }

  emitClose() {
    this.readyState = WebSocket.CLOSED;
    for (const cb of this.listeners.get('close') ?? []) cb(new Event('close'));
  }

  close() {
    this.closed = true;
    this.readyState = WebSocket.CLOSED;
  }
}

describe('mounts helpers', () => {
  it('parses valid mount add/remove events and rejects unrelated frames', () => {
    expect(
      parseMountEvent(
        JSON.stringify({
          __schema__: MOUNTS_EVENT_SCHEMA,
          action: 'added',
          name: 'Work',
          writable: true,
        }),
      ),
    ).toEqual({ action: 'added', name: 'Work', writable: true });

    expect(
      parseMountEvent(
        JSON.stringify({
          __schema__: MOUNTS_EVENT_SCHEMA,
          action: 'removed',
          name: 'Work',
        }),
      ),
    ).toEqual({ action: 'removed', name: 'Work' });

    expect(parseMountEvent('not json')).toBeUndefined();
    expect(
      parseMountEvent(JSON.stringify({ __schema__: 'other', action: 'added', name: 'Work' })),
    ).toBeUndefined();
    expect(
      parseMountEvent(
        JSON.stringify({ __schema__: MOUNTS_EVENT_SCHEMA, action: 'renamed', name: 'Work' }),
      ),
    ).toBeUndefined();
    expect(
      parseMountEvent(
        JSON.stringify({ __schema__: MOUNTS_EVENT_SCHEMA, action: 'added', name: '' }),
      ),
    ).toBeUndefined();
  });

  it('applies mount events in sorted order without duplicates', () => {
    const initial = [{ name: 'Ganymede', writable: true }];
    const withDocs = applyMountEvent(initial, { action: 'added', name: 'Docs', writable: false });
    expect(withDocs).toEqual([
      { name: 'Docs', writable: false },
      { name: 'Ganymede', writable: true },
    ]);
    const withWork = applyMountEvent(withDocs, { action: 'added', name: 'Work', writable: true });
    expect(withWork.map(m => m.name)).toEqual(['Docs', 'Ganymede', 'Work']);
    const afterRemove = applyMountEvent(withWork, { action: 'removed', name: 'Docs' });
    expect(afterRemove).toEqual([
      { name: 'Ganymede', writable: true },
      { name: 'Work', writable: true },
    ]);
  });

  it('picks a writable default directory at virtual root while preserving explicit dirs', () => {
    const mounts = [
      { name: 'Docs', writable: false },
      { name: 'Ganymede', writable: true },
      { name: 'Work', writable: true },
    ];
    expect(defaultWritableDir('Work/sub', mounts)).toBe('Work/sub');
    expect(defaultWritableDir('', mounts)).toBe('Ganymede');
    expect(defaultWritableDir('', [mounts[0]!, mounts[2]!])).toBe('Work');
    expect(defaultWritableDir('', [mounts[0]!])).toBe('');
    expect(defaultWritableDir('', [])).toBe('');
  });

  it('builds /api/events/subscribe URL with token when configured', () => {
    const withToken = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      wsUrl: 'ws://127.0.0.1:8888/',
      token: 'abc+1',
      appendToken: true,
    });
    expect(eventsSubscribeUrl(withToken)).toBe(
      'ws://127.0.0.1:8888/api/events/subscribe?token=abc%2B1',
    );
    const withoutToken = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      wsUrl: 'ws://127.0.0.1:8888/',
      token: '',
    });
    expect(eventsSubscribeUrl(withoutToken)).toBe('ws://127.0.0.1:8888/api/events/subscribe');
  });

  it('fetchMounts returns mounts on 200 and [] on 404 or error', async () => {
    const okSettings = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      fetch: vi.fn(
        async () =>
          new Response(
            JSON.stringify([
              { name: 'Ganymede', writable: true },
              { name: 'Docs', writable: false },
            ]),
            { status: 200 },
          ),
      ) as typeof fetch,
    });
    expect(await fetchMounts(okSettings)).toEqual([
      { name: 'Ganymede', writable: true },
      { name: 'Docs', writable: false },
    ]);

    const notFoundSettings = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      fetch: vi.fn(async () => new Response('not found', { status: 404 })) as typeof fetch,
    });
    expect(await fetchMounts(notFoundSettings)).toEqual([]);
  });

  it('useMounts subscribes on multi-root servers and updates on mount events', async () => {
    FakeEventSocket.instances = [];
    const seen: MountEvent[] = [];
    const settings = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      wsUrl: 'ws://127.0.0.1:8888/',
      token: 'secret',
      appendToken: true,
      fetch: vi.fn(
        async () =>
          new Response(JSON.stringify([{ name: 'Ganymede', writable: true }]), { status: 200 }),
      ) as typeof fetch,
      WebSocket: FakeEventSocket as unknown as typeof WebSocket,
    });

    const { result, unmount } = renderHook(() => useMounts(settings, ev => seen.push(ev)));
    await waitFor(() => expect(result.current).toEqual([{ name: 'Ganymede', writable: true }]));
    await waitFor(() => expect(FakeEventSocket.instances).toHaveLength(1));

    const ws = FakeEventSocket.instances[0]!;
    expect(ws.url).toBe('ws://127.0.0.1:8888/api/events/subscribe?token=secret');

    act(() => {
      ws.emitMessage(
        JSON.stringify({
          __schema__: MOUNTS_EVENT_SCHEMA,
          action: 'added',
          name: 'Work',
          writable: true,
        }),
      );
    });
    expect(result.current).toEqual([
      { name: 'Ganymede', writable: true },
      { name: 'Work', writable: true },
    ]);
    expect(seen).toEqual([{ action: 'added', name: 'Work', writable: true }]);

    act(() => {
      ws.emitMessage(
        JSON.stringify({
          __schema__: MOUNTS_EVENT_SCHEMA,
          action: 'removed',
          name: 'Work',
        }),
      );
    });
    expect(result.current).toEqual([{ name: 'Ganymede', writable: true }]);
    expect(seen).toHaveLength(2);

    unmount();
    expect(ws.closed).toBe(true);
  });

  it('useMounts does not open a socket on single-root servers', async () => {
    FakeEventSocket.instances = [];
    const settings = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      wsUrl: 'ws://127.0.0.1:8888/',
      fetch: vi.fn(async () => new Response('[]', { status: 200 })) as typeof fetch,
      WebSocket: FakeEventSocket as unknown as typeof WebSocket,
    });

    const { result } = renderHook(() => useMounts(settings));
    await waitFor(() => expect(result.current).toEqual([]));
    expect(FakeEventSocket.instances).toHaveLength(0);
  });

  it('diffMounts computes added and removed mount events cleanly', () => {
    expect(
      diffMounts(
        [
          { name: 'Ganymede', writable: true },
          { name: 'Notes', writable: true },
        ],
        [
          { name: 'Ganymede', writable: true },
          { name: 'Work', writable: false },
        ],
      ),
    ).toEqual([
      { action: 'removed', name: 'Notes', writable: true },
      { action: 'added', name: 'Work', writable: false },
    ]);
  });

  it('useMounts reconnects after disconnect and reconciles missed mount changes via /api/mounts', async () => {
    FakeEventSocket.instances = [];
    const seen: MountEvent[] = [];
    let serverMounts = [
      { name: 'Ganymede', writable: true },
      { name: 'Notes', writable: true },
    ];
    const settings = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      wsUrl: 'ws://127.0.0.1:8888/',
      fetch: vi.fn(
        async () => new Response(JSON.stringify(serverMounts), { status: 200 }),
      ) as typeof fetch,
      WebSocket: FakeEventSocket as unknown as typeof WebSocket,
    });

    const { result, unmount } = renderHook(() => useMounts(settings, ev => seen.push(ev)));
    await waitFor(() => expect(FakeEventSocket.instances).toHaveLength(1));
    act(() => FakeEventSocket.instances[0]!.emitOpen());

    // Simulate iOS suspension dropping the socket while Notes is removed and Work added.
    serverMounts = [
      { name: 'Ganymede', writable: true },
      { name: 'Work', writable: true },
    ];
    act(() => FakeEventSocket.instances[0]!.emitClose());

    // Backoff timer (1000 ms) opens a fresh socket; on open, /api/mounts reconciles the diff.
    await waitFor(() => expect(FakeEventSocket.instances).toHaveLength(2), { timeout: 3000 });
    act(() => FakeEventSocket.instances[1]!.emitOpen());

    await waitFor(() =>
      expect(result.current).toEqual([
        { name: 'Ganymede', writable: true },
        { name: 'Work', writable: true },
      ]),
    );
    expect(seen).toEqual([
      { action: 'removed', name: 'Notes', writable: true },
      { action: 'added', name: 'Work', writable: true },
    ]);
    unmount();
  });
});
