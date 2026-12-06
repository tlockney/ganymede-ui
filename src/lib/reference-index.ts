/**
 * `reference-index.json`, built beside `reference.html` (#1160): every page of
 * the offline API reference and the headings a sidebar can list. The Mac and
 * iPad apps read it natively (`ReferenceIndex.swift`); the browser web app's
 * sidebar reads it here (#1178), with the same filter.
 */
import { useEffect, useState } from 'react';

export type ReferenceEntry = {
  /** The heading as the page renders it, without Markdown markup. */
  title: string;
  /** The heading's `id`, and the `#fragment` that reaches it. */
  anchor: string;
  /** 2 for a page's own sections, 3 for what sits under them. */
  level: number;
};

export type ReferenceIndexPage = {
  id: string;
  /** The name the reference's own page switcher shows. */
  label: string;
  title: string;
  packageName: string;
  packageVersion: string;
  entries: ReferenceEntry[];
};

export type ReferenceIndex = { pages: ReferenceIndexPage[] };

export const REFERENCE_INDEX_FILE = 'reference-index.json';

const str = (v: unknown): v is string => typeof v === 'string';

/** The index in `value`, or null when it isn't one (a build without it, an HTML fallback). */
export function parseReferenceIndex(value: unknown): ReferenceIndex | null {
  if (!value || typeof value !== 'object') return null;
  const pages = (value as { pages?: unknown }).pages;
  if (!Array.isArray(pages)) return null;
  const out: ReferenceIndexPage[] = [];
  for (const p of pages as Record<string, unknown>[]) {
    if (!p || typeof p !== 'object' || !str(p.id) || !str(p.label) || !Array.isArray(p.entries)) {
      return null;
    }
    const entries: ReferenceEntry[] = [];
    for (const e of p.entries as Record<string, unknown>[]) {
      if (!e || !str(e.title) || !str(e.anchor)) return null;
      entries.push({ title: e.title, anchor: e.anchor, level: e.level === 3 ? 3 : 2 });
    }
    out.push({
      id: p.id,
      label: p.label,
      title: str(p.title) ? p.title : p.label,
      packageName: str(p.packageName) ? p.packageName : '',
      packageVersion: str(p.packageVersion) ? p.packageVersion : '',
      entries,
    });
  }
  return { pages: out };
}

/**
 * Folds case and accents, then drops whitespace and dots, so a query typed
 * the way a name is spoken matches the way it is spelled
 * (`ReferenceIndex.normalized`).
 */
export function normalizeReferenceText(text: string): string {
  return text.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/[\s.]/g, '');
}

/**
 * The pages that hold `query`, each with only its matching entries; a page
 * whose label matches keeps all of them. An empty query keeps every page
 * (`ReferenceIndex.filtered`): `host notebooks` finds `host.notebooks.run`.
 */
export function filterReferenceIndex(
  pages: readonly ReferenceIndexPage[],
  query: string,
): ReferenceIndexPage[] {
  const needle = normalizeReferenceText(query);
  if (!needle) return [...pages];
  const out: ReferenceIndexPage[] = [];
  for (const page of pages) {
    if (normalizeReferenceText(page.label).includes(needle)) {
      out.push(page);
      continue;
    }
    const entries = page.entries.filter(e => normalizeReferenceText(e.title).includes(needle));
    if (entries.length) out.push({ ...page, entries });
  }
  return out;
}

let cached: Promise<ReferenceIndex | null> | undefined;

/**
 * Fetches the index beside the page, once; null when this build has none or
 * it can't be read. A failure is not remembered, so a later show tries again.
 */
export function loadReferenceIndex(): Promise<ReferenceIndex | null> {
  cached ??= (async () => {
    try {
      const res = await fetch(new URL(REFERENCE_INDEX_FILE, document.baseURI), {
        headers: { Accept: 'application/json' },
      });
      if (!res.ok) return null;
      return parseReferenceIndex(await res.json());
    } catch {
      return null;
    }
  })().then(index => {
    if (!index) cached = undefined;
    return index;
  });
  return cached;
}

/** Forgets the fetched index (tests). */
export function resetReferenceIndexForTests(): void {
  cached = undefined;
}

export type ReferenceIndexState =
  | { status: 'idle' | 'loading' }
  | { status: 'ready'; index: ReferenceIndex }
  | { status: 'missing' };

/** The index, fetched when `enabled` first becomes true. */
export function useReferenceIndex(enabled: boolean): ReferenceIndexState {
  const [state, setState] = useState<ReferenceIndexState>({ status: 'idle' });
  const ready = state.status === 'ready';
  useEffect(() => {
    if (!enabled || ready) return;
    let live = true;
    setState({ status: 'loading' });
    void loadReferenceIndex().then(index => {
      if (live) setState(index ? { status: 'ready', index } : { status: 'missing' });
    });
    return () => {
      live = false;
    };
  }, [enabled, ready]);
  return state;
}
