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
  fetchMountsStrict,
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

  it('fetchMountsStrict returns undefined on network errors, non-2xx statuses, and malformed JSON', async () => {
    const err500 = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      fetch: vi.fn(async () => new Response('err', { status: 500 })) as typeof fetch,
    });
    expect(await fetchMountsStrict(err500)).toBeUndefined();

    const netErr = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      fetch: vi.fn(async () => {
        throw new TypeError('offline');
      }) as typeof fetch,
    });
    expect(await fetchMountsStrict(netErr)).toBeUndefined();

    const badJson = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      fetch: vi.fn(async () => new Response('{"not":"array"}', { status: 200 })) as typeof fetch,
    });
    expect(await fetchMountsStrict(badJson)).toBeUndefined();
  });

  it('reconcile leaves mounts untouched and emits zero removed events on transient 500 or network error', async () => {
    FakeEventSocket.instances = [];
    const seen: MountEvent[] = [];
    let call = 0;
    const settings = ServerConnection.makeSettings({
      baseUrl: 'http://127.0.0.1:8888/',
      wsUrl: 'ws://127.0.0.1:8888/',
      fetch: vi.fn(async () => {
        call += 1;
        if (call === 1) {
          return new Response(
            JSON.stringify([
              { name: 'Ganymede', writable: true },
              { name: 'Notes', writable: true },
            ]),
            { status: 200 },
          );
        }
        if (call === 2) {
          throw new TypeError('network hiccup');
        }
        if (call === 3) {
          return new Response('unavailable', { status: 503 });
        }
        return new Response(
          JSON.stringify([
            { name: 'Ganymede', writable: true },
            { name: 'Notes', writable: true },
            { name: 'Work', writable: true },
          ]),
          { status: 200 },
        );
      }) as typeof fetch,
      WebSocket: FakeEventSocket as unknown as typeof WebSocket,
    });

    const { result, unmount } = renderHook(() => useMounts(settings, ev => seen.push(ev)));
    await waitFor(() => expect(FakeEventSocket.instances).toHaveLength(1));
    act(() => FakeEventSocket.instances[0]!.emitOpen());

    // Disconnect and reconnect while GET /api/mounts throws (call 2).
    act(() => FakeEventSocket.instances[0]!.emitClose());
    await waitFor(() => expect(FakeEventSocket.instances).toHaveLength(2), { timeout: 3000 });
    act(() => FakeEventSocket.instances[1]!.emitOpen());

    await waitFor(() => expect(call).toBeGreaterThanOrEqual(2));
    // Mounts remain intact and ZERO removed events were emitted.
    expect(result.current).toEqual([
      { name: 'Ganymede', writable: true },
      { name: 'Notes', writable: true },
    ]);
    expect(seen).toEqual([]);

    // Next retry hits 503 (call 3): still intact, zero removed events;
    // then succeeds (call 4) and reconciles Work cleanly.
    await waitFor(() => expect(call).toBeGreaterThanOrEqual(4), { timeout: 5000 });
    await waitFor(() =>
      expect(result.current).toEqual([
        { name: 'Ganymede', writable: true },
        { name: 'Notes', writable: true },
        { name: 'Work', writable: true },
      ]),
    );
    expect(seen).toEqual([{ action: 'added', name: 'Work', writable: true }]);
    unmount();
  });

  it('ignores stale CLOSING socket events on reconnectNow and reconciles after initial connect failure', async () => {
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

    // Scenario A: initial socket ws1 closes BEFORE ever opening, while server removes Notes.
    const ws1 = FakeEventSocket.instances[0]!;
    serverMounts = [{ name: 'Ganymede', writable: true }];
    act(() => ws1.emitClose());

    // Retry ws2 opens -> MUST reconcile even though ws1 never opened!
    await waitFor(() => expect(FakeEventSocket.instances).toHaveLength(2), { timeout: 3000 });
    const ws2 = FakeEventSocket.instances[1]!;
    act(() => ws2.emitOpen());
    await waitFor(() => expect(result.current).toEqual([{ name: 'Ganymede', writable: true }]));
    expect(seen).toEqual([{ action: 'removed', name: 'Notes', writable: true }]);

    // Scenario B: ws2 enters CLOSING while online triggers reconnectNow -> ws3 opens.
    // Late close/message from ws2 must NOT open a duplicate ws4 or emit duplicate events.
    ws2.readyState = WebSocket.CLOSING;
    act(() => {
      window.dispatchEvent(new Event('online'));
    });
    expect(FakeEventSocket.instances).toHaveLength(3);
    const ws3 = FakeEventSocket.instances[2]!;
    act(() => ws3.emitOpen());

    act(() => {
      ws2.emitMessage(
        JSON.stringify({
          __schema__: MOUNTS_EVENT_SCHEMA,
          action: 'added',
          name: 'Stale',
          writable: true,
        }),
      );
      ws2.emitClose();
    });
    await act(async () => {
      await new Promise(r => setTimeout(r, 1200));
    });
    expect(FakeEventSocket.instances).toHaveLength(3);
    expect(result.current).toEqual([{ name: 'Ganymede', writable: true }]);
    unmount();
  });
});
