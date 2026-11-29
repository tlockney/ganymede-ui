/**
 * Multi-root named mounts (#465, tlockney/ganymede#1013): read-only discovery
 * via `GET /api/mounts` and live mount-change events on `/api/events/subscribe`.
 */
import { URLExt } from '@jupyterlab/coreutils';
import { ServerConnection } from '@jupyterlab/services';

/** One active named mount as reported by `GET /api/mounts`. */
export type MountInfo = {
  name: string;
  writable: boolean;
};

/** Schema id of mount-change events emitted on `/api/events/subscribe`. */
export const MOUNTS_EVENT_SCHEMA = 'https://ganymede-server.com/events/mounts/v1';

/** One runtime mount addition or removal broadcast by the server. */
export type MountEvent = {
  action: 'added' | 'removed';
  name: string;
  writable: boolean;
};

/** Parses a `/api/events/subscribe` emission into a `MountEvent`, or undefined if unrelated. */
export function parseMountEvent(event: unknown): MountEvent | undefined {
  if (!event || typeof event !== 'object') return undefined;
  const record = event as Record<string, unknown>;
  if (record.__schema__ !== MOUNTS_EVENT_SCHEMA) return undefined;
  const action = record.action;
  if (action !== 'added' && action !== 'removed') return undefined;
  const name = record.name;
  if (typeof name !== 'string' || !name) return undefined;
  const writable = record.writable;
  if (typeof writable !== 'boolean') return undefined;
  return { action, name, writable };
}

/**
 * Fetches the active mounts from `GET /api/mounts`. Returns `[]` in single-root
 * mode, on older servers (404), or if the request or response fails.
 */
export async function fetchMounts(settings: ServerConnection.ISettings): Promise<MountInfo[]> {
  try {
    const url = URLExt.join(settings.baseUrl, 'api/mounts');
    const res = await ServerConnection.makeRequest(url, { method: 'GET' }, settings);
    if (!res.ok) return [];
    const body: unknown = await res.json();
    if (!Array.isArray(body)) return [];
    const mounts: MountInfo[] = [];
    for (const item of body) {
      if (
        item &&
        typeof item === 'object' &&
        typeof (item as Record<string, unknown>).name === 'string' &&
        (item as Record<string, unknown>).name &&
        typeof (item as Record<string, unknown>).writable === 'boolean'
      ) {
        const entry = item as MountInfo;
        mounts.push({ name: entry.name, writable: entry.writable });
      }
    }
    return mounts;
  } catch {
    return [];
  }
}

/**
 * Default writable mount for top-level actions when sitting at the read-only
 * virtual root (`""`): prefers `"Ganymede"` when present and writable, else
 * the first writable mount, else `null`.
 */
export function defaultWritableMount(mounts: readonly MountInfo[]): string | null {
  const app = mounts.find(m => m.name === 'Ganymede' && m.writable);
  if (app) return app.name;
  const first = mounts.find(m => m.writable);
  return first ? first.name : null;
}

/** Applies a runtime `MountEvent` to the current mount list, sorted by name. */
export function applyMountEvent(mounts: readonly MountInfo[], event: MountEvent): MountInfo[] {
  const without = mounts.filter(m => m.name !== event.name);
  if (event.action === 'removed') return without;
  return [...without, { name: event.name, writable: event.writable }].sort((a, b) =>
    a.name.localeCompare(b.name),
  );
}
