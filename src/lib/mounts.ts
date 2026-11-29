/**
 * Multi-root named mounts support for Ganymede v0.19.1+ (#465, ganymede#1013):
 * reads `GET /api/mounts` (empty in single-root mode) and listens for live
 * mount add/remove events multiplexed on `/api/events/subscribe`.
 */
import { useEffect, useRef, useState } from 'react';
import { URLExt } from '@jupyterlab/coreutils';
import { ServerConnection } from '@jupyterlab/services';

/** Event schema emitted on `/api/events/subscribe` when mounts change. */
export const MOUNTS_EVENT_SCHEMA = 'https://ganymede-server.com/events/mounts/v1';

export type MountInfo = {
  name: string;
  writable: boolean;
};

export type MountEvent = {
  action: 'added' | 'removed';
  name: string;
  writable?: boolean;
};

/** Parses a `/api/events/subscribe` frame as a mount add/remove event, or undefined. */
export function parseMountEvent(raw: string): MountEvent | undefined {
  let data: unknown;
  try {
    data = JSON.parse(raw);
  } catch {
    return undefined;
  }
  if (!data || typeof data !== 'object') return undefined;
  const obj = data as Record<string, unknown>;
  if (obj.__schema__ !== MOUNTS_EVENT_SCHEMA) return undefined;
  if (obj.action !== 'added' && obj.action !== 'removed') return undefined;
  if (typeof obj.name !== 'string' || !obj.name) return undefined;
  return {
    action: obj.action,
    name: obj.name,
    ...(typeof obj.writable === 'boolean' ? { writable: obj.writable } : {}),
  };
}

/**
 * Fetches active mounts from `GET /api/mounts`; returns `undefined` on network
 * error, non-2xx HTTP status, or malformed JSON so reconnect reconciliation
 * never mistakes a transient failure for every mount being removed (#465).
 */
export async function fetchMountsStrict(
  settings: ServerConnection.ISettings,
): Promise<MountInfo[] | undefined> {
  try {
    const url = URLExt.join(settings.baseUrl, 'api/mounts');
    const res = await ServerConnection.makeRequest(url, {}, settings);
    if (!res.ok) return undefined;
    const data: unknown = await res.json();
    if (!Array.isArray(data)) return undefined;
    return data
      .filter(
        (m): m is MountInfo =>
          !!m &&
          typeof m === 'object' &&
          typeof (m as Record<string, unknown>).name === 'string' &&
          typeof (m as Record<string, unknown>).writable === 'boolean',
      )
      .map(m => ({ name: m.name, writable: m.writable }));
  } catch {
    return undefined;
  }
}

/** Fetches active mounts from `GET /api/mounts`; returns `[]` in single-root mode or when unsupported. */
export async function fetchMounts(settings: ServerConnection.ISettings): Promise<MountInfo[]> {
  return (await fetchMountsStrict(settings)) ?? [];
}

/** Applies a live mount event to a sorted mount list. */
export function applyMountEvent(mounts: readonly MountInfo[], event: MountEvent): MountInfo[] {
  const next = mounts.filter(m => m.name !== event.name);
  if (event.action === 'added') {
    next.push({ name: event.name, writable: event.writable ?? true });
    next.sort((a, b) => a.name.localeCompare(b.name));
  }
  return next;
}

/** Computes synthetic mount events needed to reconcile `before` with `after` after reconnect. */
export function diffMounts(
  before: readonly MountInfo[],
  after: readonly MountInfo[],
): MountEvent[] {
  const events: MountEvent[] = [];
  const afterByName = new Map(after.map(m => [m.name, m]));
  const beforeByName = new Map(before.map(m => [m.name, m]));
  for (const prev of before) {
    if (!afterByName.has(prev.name)) {
      events.push({ action: 'removed', name: prev.name, writable: prev.writable });
    }
  }
  for (const curr of after) {
    const prev = beforeByName.get(curr.name);
    if (!prev || prev.writable !== curr.writable) {
      events.push({ action: 'added', name: curr.name, writable: curr.writable });
    }
  }
  return events;
}

/**
 * Resolves the writable target folder for creating notebooks or copying examples.
 * Keeps a non-empty `dir` as-is; at the virtual multi-root `''` (when `mounts`
 * is non-empty), picks the writable `'Ganymede'` mount if present, else the
 * first writable mount.
 */
export function defaultWritableDir(dir: string, mounts: readonly MountInfo[]): string {
  if (dir || mounts.length === 0) return dir;
  const appMount = mounts.find(m => m.name === 'Ganymede' && m.writable);
  if (appMount) return appMount.name;
  const firstWritable = mounts.find(m => m.writable);
  return firstWritable?.name ?? '';
}

/** Builds the `/api/events/subscribe` WebSocket URL for `settings`, appending token when configured. */
export function eventsSubscribeUrl(settings: ServerConnection.ISettings): string {
  const base = URLExt.join(settings.wsUrl, 'api/events/subscribe');
  if (!settings.token || !settings.appendToken) return base;
  const sep = base.includes('?') ? '&' : '?';
  return `${base}${sep}token=${encodeURIComponent(settings.token)}`;
}

/** Backoff limits (ms) when reconnecting `/api/events/subscribe`. */
const RECONNECT_INITIAL_MS = 1000;
const RECONNECT_MAX_MS = 30_000;

/**
 * Loads active mounts from `GET /api/mounts` and, on multi-root servers,
 * subscribes to `/api/events/subscribe` for live mount attach/detach events,
 * reconnecting with backoff and reconciling via `GET /api/mounts` after any
 * disconnect (for example after iOS suspends the page).
 */
export function useMounts(
  settings: ServerConnection.ISettings | undefined,
  onEvent?: (event: MountEvent) => void,
): MountInfo[] {
  const [mounts, setMounts] = useState<MountInfo[]>([]);
  const [multiRoot, setMultiRoot] = useState(false);
  const mountsRef = useRef(mounts);
  mountsRef.current = mounts;
  const onEventRef = useRef(onEvent);
  onEventRef.current = onEvent;

  useEffect(() => {
    mountsRef.current = [];
    setMounts([]);
    setMultiRoot(false);
    if (!settings) return;
    let cancelled = false;
    void fetchMounts(settings).then(found => {
      if (cancelled) return;
      mountsRef.current = found;
      setMounts(found);
      if (found.length > 0) setMultiRoot(true);
    });
    return () => {
      cancelled = true;
    };
  }, [settings]);

  useEffect(() => {
    if (!settings || !multiRoot) return;
    const WS = settings.WebSocket;
    if (typeof WS !== 'function') return;

    let cancelled = false;
    let ws: WebSocket | undefined;
    let wsCleanup: (() => void) | undefined;
    let reconnectTimer: number | undefined;
    let reconcileTimer: number | undefined;
    let attempt = 0;
    let reconcileAttempt = 0;
    let needsReconcile = false;

    const clearTimer = () => {
      if (reconnectTimer !== undefined) {
        window.clearTimeout(reconnectTimer);
        reconnectTimer = undefined;
      }
    };

    const clearReconcileTimer = () => {
      if (reconcileTimer !== undefined) {
        window.clearTimeout(reconcileTimer);
        reconcileTimer = undefined;
      }
    };

    const detachCurrentSocket = () => {
      const cleanup = wsCleanup;
      wsCleanup = undefined;
      ws = undefined;
      cleanup?.();
    };

    const reconcile = async (socket: WebSocket) => {
      clearReconcileTimer();
      const fresh = await fetchMountsStrict(settings);
      if (cancelled || socket !== ws) return;
      if (fresh === undefined) {
        // Transient network / 5xx error: keep current mounts intact and retry on backoff.
        const delay = Math.min(RECONNECT_INITIAL_MS * 2 ** reconcileAttempt, RECONNECT_MAX_MS);
        reconcileAttempt += 1;
        reconcileTimer = window.setTimeout(() => {
          reconcileTimer = undefined;
          if (!cancelled && socket === ws) void reconcile(socket);
        }, delay);
        return;
      }
      reconcileAttempt = 0;
      const changes = diffMounts(mountsRef.current, fresh);
      mountsRef.current = fresh;
      setMounts(fresh);
      for (const change of changes) {
        onEventRef.current?.(change);
      }
    };

    const scheduleReconnect = () => {
      if (cancelled || reconnectTimer !== undefined) return;
      const delay = Math.min(RECONNECT_INITIAL_MS * 2 ** attempt, RECONNECT_MAX_MS);
      attempt += 1;
      reconnectTimer = window.setTimeout(() => {
        reconnectTimer = undefined;
        connect();
      }, delay);
    };

    const connect = () => {
      if (cancelled) return;
      clearTimer();
      clearReconcileTimer();
      detachCurrentSocket();
      try {
        const socket = new WS(eventsSubscribeUrl(settings));
        ws = socket;

        const handleOpen = () => {
          if (cancelled || socket !== ws) return;
          attempt = 0;
          if (needsReconcile) {
            needsReconcile = false;
            reconcileAttempt = 0;
            void reconcile(socket);
          }
        };

        const handleMessage = (ev: MessageEvent) => {
          if (cancelled || socket !== ws) return;
          if (typeof ev.data !== 'string') return;
          const event = parseMountEvent(ev.data);
          if (!event) return;
          const next = applyMountEvent(mountsRef.current, event);
          mountsRef.current = next;
          setMounts(next);
          onEventRef.current?.(event);
        };

        const handleClose = () => {
          if (cancelled || socket !== ws) return;
          detachCurrentSocket();
          clearReconcileTimer();
          needsReconcile = true;
          scheduleReconnect();
        };

        socket.addEventListener('open', handleOpen);
        socket.addEventListener('message', handleMessage);
        socket.addEventListener('close', handleClose);
        wsCleanup = () => {
          socket.removeEventListener('open', handleOpen);
          socket.removeEventListener('message', handleMessage);
          socket.removeEventListener('close', handleClose);
          try {
            socket.close();
          } catch {
            // Ignore close errors on already-closed sockets.
          }
        };
      } catch {
        needsReconcile = true;
        scheduleReconnect();
      }
    };

    const reconnectNow = () => {
      if (cancelled) return;
      if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) {
        return;
      }
      needsReconcile = true;
      attempt = 0;
      connect();
    };

    const onVisibility = () => {
      if (document.visibilityState === 'visible') reconnectNow();
    };

    connect();
    window.addEventListener('online', reconnectNow);
    document.addEventListener('visibilitychange', onVisibility);

    return () => {
      cancelled = true;
      clearTimer();
      clearReconcileTimer();
      window.removeEventListener('online', reconnectNow);
      document.removeEventListener('visibilitychange', onVisibility);
      detachCurrentSocket();
    };
  }, [settings, multiRoot]);

  return mounts;
}
