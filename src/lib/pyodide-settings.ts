/**
 * Settings for the in-browser Pyodide Python kernel (#294).
 *
 * Persists whether `%pip` and `micropip` may fetch unbundled packages from
 * PyPI and the Pyodide package index when cell code installs them. On by
 * default: nothing is fetched at kernel start or when importing bundled
 * packages (`numpy`, `pandas`, `matplotlib`, `ipywidgets`).
 *
 * When the Apple apps own the setting, they inject
 * `window.ganymedePyodideInstallPackages` before the page loads; in a browser
 * the Settings sheet keeps it in `localStorage`.
 */

export const PYODIDE_INSTALL_PACKAGES_LABEL = 'Install Python packages from the internet';
export const PYODIDE_SETTINGS_KEY = 'ganymede-ui:pyodide';

export interface PyodideSettings {
  /** Whether `%pip` / `micropip` may fetch unbundled packages over the internet. */
  allowPackageInstalls: boolean;
}

export const DEFAULT_PYODIDE_SETTINGS: PyodideSettings = {
  allowPackageInstalls: true,
};

export type PyodideSettingState = {
  settings: PyodideSettings;
  /** Who keeps the setting: the Apple app, or this page. */
  owner: 'app' | 'page';
};

declare global {
  interface Window {
    /** Set by the Apple apps before the page loads: the user's choice in the app. */
    ganymedePyodideInstallPackages?: boolean;
  }
}

type PyodideWindow = Pick<Window, 'ganymedePyodideInstallPackages'>;
type ReadableStorage = Pick<Storage, 'getItem'>;
type WritableStorage = Pick<Storage, 'setItem'>;

function safeWindow(): PyodideWindow {
  return typeof window !== 'undefined' ? window : {};
}

function safeStorage(): Storage | null {
  try {
    return globalThis.localStorage ?? null;
  } catch {
    return null;
  }
}

/**
 * In-memory fallback used only when `localStorage` is unavailable or refuses
 * reads/writes (for example Safari private browsing or blocked storage), so
 * toggling the setting still applies to newly started kernels in this tab.
 */
let memoryFallback: PyodideSettings | undefined;

const listeners = new Set<(settings: PyodideSettings) => void>();

export function parsePyodideSettings(value: unknown): PyodideSettings {
  if (!value || typeof value !== 'object') return { ...DEFAULT_PYODIDE_SETTINGS };
  const raw = value as Record<string, unknown>;
  return {
    allowPackageInstalls: raw.allowPackageInstalls !== false,
  };
}

/** Reads the setting along with whether the native app or this page owns it. */
export function pyodideSetting(
  win: PyodideWindow = safeWindow(),
  store: ReadableStorage | null = safeStorage(),
): PyodideSettingState {
  if (typeof win.ganymedePyodideInstallPackages === 'boolean') {
    return {
      settings: { allowPackageInstalls: win.ganymedePyodideInstallPackages },
      owner: 'app',
    };
  }
  if (!store) {
    return {
      settings: memoryFallback ? { ...memoryFallback } : { ...DEFAULT_PYODIDE_SETTINGS },
      owner: 'page',
    };
  }
  try {
    const raw = store.getItem(PYODIDE_SETTINGS_KEY);
    const parsed: unknown = raw ? JSON.parse(raw) : null;
    return { settings: parsePyodideSettings(parsed), owner: 'page' };
  } catch {
    return {
      settings: memoryFallback ? { ...memoryFallback } : { ...DEFAULT_PYODIDE_SETTINGS },
      owner: 'page',
    };
  }
}

/** Loads the effective Pyodide settings, defaulting to internet installs enabled. */
export function loadPyodideSettings(
  store: ReadableStorage | null = safeStorage(),
  win: PyodideWindow = safeWindow(),
): PyodideSettings {
  return pyodideSetting(win, store).settings;
}

/** Persists the browser's Pyodide settings and notifies listeners. */
export function savePyodideSettings(
  settings: PyodideSettings,
  store: WritableStorage | null = safeStorage(),
): void {
  const normalized = parsePyodideSettings(settings);
  if (!store) {
    memoryFallback = normalized;
  } else {
    try {
      store.setItem(PYODIDE_SETTINGS_KEY, JSON.stringify(normalized));
      memoryFallback = undefined;
    } catch {
      // Storage blocked or full: keep the choice for the lifetime of this tab.
      memoryFallback = normalized;
    }
  }
  listeners.forEach(listener => listener({ ...normalized }));
}

/** Calls `listener` after each save until the returned function is called. */
export function onPyodideSettingsChange(listener: (settings: PyodideSettings) => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** Clears the in-memory fallback (for tests). */
export function resetPyodideSettingsFallback(): void {
  memoryFallback = undefined;
}
