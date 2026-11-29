import { describe, expect, it } from 'vitest';
import { ServerConnection } from '@jupyterlab/services';
import {
  MOUNTS_EVENT_SCHEMA,
  applyMountEvent,
  defaultWritableMount,
  fetchMounts,
  parseMountEvent,
} from './mounts';

function settings(handler: (url: string) => Promise<Response> | Response) {
  return ServerConnection.makeSettings({
    baseUrl: 'http://127.0.0.1:8888/',
    token: 'tok',
    appendToken: true,
    fetch: (async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url;
      return await handler(url);
    }) as typeof fetch,
  });
}

describe('fetchMounts', () => {
  it('returns parsed mounts from GET /api/mounts', async () => {
    let seen = '';
    const s = settings(url => {
      seen = url;
      return new Response(
        JSON.stringify([
          { name: 'Ganymede', writable: true },
          { name: 'Docs', writable: false },
        ]),
      );
    });
    expect(await fetchMounts(s)).toEqual([
      { name: 'Ganymede', writable: true },
      { name: 'Docs', writable: false },
    ]);
    expect(seen).toMatch(/^http:\/\/127\.0\.0\.1:8888\/api\/mounts/);
  });

  it('returns [] on 404, non-array responses, or network failures', async () => {
    expect(await fetchMounts(settings(() => new Response('Not found', { status: 404 })))).toEqual(
      [],
    );
    expect(await fetchMounts(settings(() => new Response(JSON.stringify({ mounts: [] }))))).toEqual(
      [],
    );
    expect(
      await fetchMounts(
        settings(() => {
          throw new TypeError('offline');
        }),
      ),
    ).toEqual([]);
  });

  it('ignores malformed mount entries', async () => {
    const s = settings(
      () =>
        new Response(
          JSON.stringify([
            { name: 'Work', writable: true },
            { name: '', writable: true },
            { name: 'Bad' },
            null,
          ]),
        ),
    );
    expect(await fetchMounts(s)).toEqual([{ name: 'Work', writable: true }]);
  });
});

describe('parseMountEvent', () => {
  it('parses valid added and removed mount events', () => {
    expect(
      parseMountEvent({
        __schema__: MOUNTS_EVENT_SCHEMA,
        __schema_version__: 1,
        action: 'added',
        name: 'Notes',
        writable: true,
      }),
    ).toEqual({ action: 'added', name: 'Notes', writable: true });

    expect(
      parseMountEvent({
        __schema__: MOUNTS_EVENT_SCHEMA,
        action: 'removed',
        name: 'Notes',
        writable: false,
      }),
    ).toEqual({ action: 'removed', name: 'Notes', writable: false });
  });

  it('ignores events with other schemas or missing fields', () => {
    expect(parseMountEvent(null)).toBeUndefined();
    expect(
      parseMountEvent({
        __schema__: 'https://ganymede-server.com/events/write/v1',
        action: 'added',
        name: 'Notes',
        writable: true,
      }),
    ).toBeUndefined();
    expect(
      parseMountEvent({
        __schema__: MOUNTS_EVENT_SCHEMA,
        action: 'updated',
        name: 'Notes',
        writable: true,
      }),
    ).toBeUndefined();
    expect(
      parseMountEvent({
        __schema__: MOUNTS_EVENT_SCHEMA,
        action: 'added',
        name: '',
        writable: true,
      }),
    ).toBeUndefined();
    expect(
      parseMountEvent({
        __schema__: MOUNTS_EVENT_SCHEMA,
        action: 'added',
        name: 'Notes',
      }),
    ).toBeUndefined();
  });
});

describe('defaultWritableMount', () => {
  it('prefers writable Ganymede over earlier mounts', () => {
    expect(
      defaultWritableMount([
        { name: 'Alpha', writable: true },
        { name: 'Ganymede', writable: true },
      ]),
    ).toBe('Ganymede');
  });

  it('falls back to the first writable mount when Ganymede is absent or read-only', () => {
    expect(
      defaultWritableMount([
        { name: 'Docs', writable: false },
        { name: 'Ganymede', writable: false },
        { name: 'Work', writable: true },
      ]),
    ).toBe('Work');
  });

  it('returns null when no mount is writable', () => {
    expect(defaultWritableMount([])).toBeNull();
    expect(defaultWritableMount([{ name: 'Docs', writable: false }])).toBeNull();
  });
});

describe('applyMountEvent', () => {
  it('adds, updates, and removes mounts sorted by name', () => {
    const start = [{ name: 'Beta', writable: true }];
    const added = applyMountEvent(start, { action: 'added', name: 'Alpha', writable: false });
    expect(added).toEqual([
      { name: 'Alpha', writable: false },
      { name: 'Beta', writable: true },
    ]);
    const removed = applyMountEvent(added, { action: 'removed', name: 'Beta', writable: true });
    expect(removed).toEqual([{ name: 'Alpha', writable: false }]);
  });
});
