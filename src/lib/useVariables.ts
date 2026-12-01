import { useCallback, useEffect, useRef, useState } from 'react';
import {
  type ChildVariablesOptions,
  type CollectionSortBy,
  DEFAULT_PAGE_SIZE,
  EVAL_PATH_ROOT,
  NO_INSPECTOR_CAPABILITIES,
  PIN_PATH_PREFIX,
  type RootSort,
  type SortDir,
  type DebugKernel,
  type InspectorCapabilities,
  type Variable,
  canListVariables,
  childVariablesPage,
  evaluateReadOnly,
  hideFunctionsEnabled,
  inspectVariables,
  inspectorCapabilities,
  isSyntheticVariablePath,
  setHideFunctionsEnabled,
  subscribeHideFunctions,
  variableTotal,
} from './variables';
import { messageOf } from './problems';

const MAX_PINNED = 12;
const MAX_HISTORY = 50;
const COLLECTION_FILTER_DEBOUNCE_MS = 150;

/** Pagination window for an expanded or focused container. */
export type VariablePageInfo = {
  start: number;
  count: number;
  total: number;
  pageSize: number;
  /** Unfiltered collection size when a kernel-side filter narrowed `total`. */
  unfilteredTotal?: number;
  truncated?: boolean;
};

/** A row of the tree: a variable, where it is (its names from the top), and its current page of members once asked for. */
export type VariableNode = Variable & {
  path: string[];
  children?: VariableNode[];
  page?: VariablePageInfo;
  loading?: boolean;
};

/** Filter, sort, and visibility controls for the Variables inspector (#1087). */
export type VariablesQuery = {
  rootFilter: string;
  rootSort: RootSort;
  hideFunctions: boolean;
  collectionFilter: string;
  collectionSortBy: CollectionSortBy;
  collectionSortDir: SortDir;
};

/** State of the ephemeral bottom read-only expression bar (#1087). */
export type EvalState =
  | { kind: 'loading'; expression: string }
  | { kind: 'result'; expression: string; node: VariableNode }
  | { kind: 'error'; expression: string; message: string; hint?: string; sideEffect: boolean };

/** A pinned watch expression re-evaluated automatically when the kernel returns to idle (#1087). */
export type PinnedExpression = {
  id: string;
  expression: string;
  loading?: boolean;
  node?: VariableNode;
  error?: string;
  hint?: string;
  sideEffect?: boolean;
};

export type ReadyVariablesState = {
  kind: 'ready';
  variables: VariableNode[];
  capabilities: InspectorCapabilities;
  focusPath: string[];
  query?: VariablesQuery;
  evalState?: EvalState | null;
  pinned?: PinnedExpression[];
};

export type VariablesState =
  | { kind: 'no-kernel' }
  | { kind: 'unsupported' }
  | { kind: 'loading' }
  | { kind: 'error'; message: string }
  | ReadyVariablesState;

const key = (path: string[]) => path.join('\u0000');

export function defaultVariablesQuery(hideFunctions = hideFunctionsEnabled()): VariablesQuery {
  return {
    rootFilter: '',
    rootSort: 'name-asc',
    hideFunctions,
    collectionFilter: '',
    collectionSortBy: 'natural',
    collectionSortDir: 'asc',
  };
}

/** Cached capabilities per kernel connection so refreshes don't repeat `debugInfo`. */
const capabilityCache = new WeakMap<DebugKernel, InspectorCapabilities>();

async function capabilitiesOf(kernel: DebugKernel): Promise<InspectorCapabilities> {
  const cached = capabilityCache.get(kernel);
  if (cached) return cached;
  const caps = await inspectorCapabilities(kernel);
  capabilityCache.set(kernel, caps);
  return caps;
}

/** Kernels observed to ignore `count` and return full collections starting from 0. */
const nonPagingKernels = new WeakSet<DebugKernel>();

type ServerQueryOpts = Pick<ChildVariablesOptions, 'query' | 'sortBy' | 'sortDir'>;

function serverQueryOptionsFor(
  path: string[],
  focusPath: string[],
  query: VariablesQuery,
  capabilities: InspectorCapabilities,
): ServerQueryOpts | undefined {
  if (!focusPath.length || key(path) !== key(focusPath)) return undefined;
  const opts: ServerQueryOpts = {};
  const trimmed = query.collectionFilter.trim();
  if (capabilities.filter && trimmed) opts.query = trimmed;
  if (capabilities.sort && query.collectionSortBy !== 'natural') {
    opts.sortBy = query.collectionSortBy;
    opts.sortDir = query.collectionSortDir;
  }
  return Object.keys(opts).length > 0 ? opts : undefined;
}

/**
 * Reads one page `[start, start + pageSize)` of `node`'s children.
 * If a kernel is observed ignoring `count` and returning the full collection,
 * slices client-side so the UI and native bridge stay bounded to `pageSize`
 * rows and shrink-clamping works reliably.
 */
async function fetchNodePage(
  kernel: DebugKernel,
  node: VariableNode,
  start: number,
  pageSize: number,
  queryOpts?: ServerQueryOpts,
): Promise<{ children: VariableNode[]; page: VariablePageInfo }> {
  const safeSize = Math.max(1, Math.floor(pageSize));
  const fallbackTotal = queryOpts?.query ? undefined : variableTotal(node);
  let safeStart = Math.max(0, Math.floor(start));
  if (fallbackTotal === 0) {
    safeStart = 0;
  } else if (fallbackTotal !== undefined && safeStart >= fallbackTotal) {
    safeStart = Math.floor((fallbackTotal - 1) / safeSize) * safeSize;
  }

  const reply = await childVariablesPage(kernel, node.variablesReference, {
    start: safeStart,
    count: safeSize,
    ...(queryOpts ?? {}),
  });

  if (reply.variables.length > safeSize) nonPagingKernels.add(kernel);
  // Older kernels or non-paging adapters ignore `start`/`count` and return the
  // entire collection starting at 0, even once the collection shrinks to <= safeSize.
  const clientSlice = nonPagingKernels.has(kernel) || reply.variables.length > safeSize;

  const unfilteredTotal =
    reply.total !== undefined &&
    reply.totalMatched !== undefined &&
    reply.totalMatched !== reply.total
      ? reply.total
      : undefined;

  if (clientSlice) {
    const total = reply.totalMatched ?? reply.total ?? reply.variables.length;
    const clampedStart =
      total === 0
        ? 0
        : safeStart >= total
          ? Math.floor((total - 1) / safeSize) * safeSize
          : safeStart;
    const slice = reply.variables.slice(clampedStart, clampedStart + safeSize);
    return {
      children: slice.map(c => ({ ...c, path: [...node.path, c.name] })),
      page: {
        start: clampedStart,
        count: slice.length,
        total,
        pageSize: safeSize,
        ...(unfilteredTotal !== undefined ? { unfilteredTotal } : {}),
        ...(reply.truncated ? { truncated: true } : {}),
      },
    };
  }

  const total =
    reply.totalMatched ??
    reply.total ??
    (reply.variables.length > 0
      ? Math.max(safeStart + reply.variables.length, fallbackTotal ?? 0)
      : (fallbackTotal ?? 0));

  if (total === 0) {
    return {
      children: [],
      page: {
        start: 0,
        count: 0,
        total: 0,
        pageSize: safeSize,
        ...(unfilteredTotal !== undefined ? { unfilteredTotal } : {}),
        ...(reply.truncated ? { truncated: true } : {}),
      },
    };
  }

  // If the collection shrank past the remembered offset on refresh, clamp to the last valid page.
  if (safeStart >= total) {
    const clampedStart = Math.floor((total - 1) / safeSize) * safeSize;
    if (clampedStart !== safeStart) {
      return fetchNodePage(kernel, node, clampedStart, safeSize, queryOpts);
    }
  }

  return {
    children: reply.variables.map(c => ({ ...c, path: [...node.path, c.name] })),
    page: {
      start: safeStart,
      count: reply.variables.length,
      total,
      pageSize: safeSize,
      ...(unfilteredTotal !== undefined ? { unfilteredTotal } : {}),
      ...(reply.truncated ? { truncated: true } : {}),
    },
  };
}

/** Finds a node in root variables, pinned watch trees, or the ephemeral eval tree. Pure. */
export function findVariableNode(state: VariablesState, path: string[]): VariableNode | undefined {
  if (state.kind !== 'ready' || !path.length) return undefined;
  const head = path[0]!;
  if (head === EVAL_PATH_ROOT) {
    if (state.evalState?.kind !== 'result') return undefined;
    if (path.length === 1) return state.evalState.node;
    return nodeAt(state.evalState.node.children ?? [], path.slice(1));
  }
  if (head.startsWith(PIN_PATH_PREFIX)) {
    const pinId = head.slice(PIN_PATH_PREFIX.length);
    const entry = state.pinned?.find(p => p.id === pinId);
    if (!entry?.node) return undefined;
    if (path.length === 1) return entry.node;
    return nodeAt(entry.node.children ?? [], path.slice(1));
  }
  return nodeAt(state.variables, path);
}

function updateVariableTree(
  state: ReadyVariablesState,
  path: string[],
  update: (node: VariableNode) => VariableNode,
): ReadyVariablesState {
  const head = path[0];
  if (!head) return state;
  if (head === EVAL_PATH_ROOT) {
    if (state.evalState?.kind !== 'result') return state;
    const node =
      path.length === 1
        ? update(state.evalState.node)
        : {
            ...state.evalState.node,
            children: withNode(state.evalState.node.children ?? [], path.slice(1), update),
          };
    return { ...state, evalState: { ...state.evalState, node } };
  }
  if (head.startsWith(PIN_PATH_PREFIX)) {
    const pinId = head.slice(PIN_PATH_PREFIX.length);
    if (!state.pinned) return state;
    return {
      ...state,
      pinned: state.pinned.map(entry => {
        if (entry.id !== pinId || !entry.node) return entry;
        const node =
          path.length === 1
            ? update(entry.node)
            : {
                ...entry.node,
                children: withNode(entry.node.children ?? [], path.slice(1), update),
              };
        return { ...entry, node };
      }),
    };
  }
  return { ...state, variables: withNode(state.variables, path, update) };
}

function dropPathsUnder(set: Set<string>, rootSegment: string): Set<string> {
  const prefix = `${rootSegment}\u0000`;
  let changed = false;
  const next = new Set<string>();
  for (const entry of set) {
    if (entry === rootSegment || entry.startsWith(prefix)) {
      changed = true;
    } else {
      next.add(entry);
    }
  }
  return changed ? next : set;
}

function deleteMapKeysUnder<T>(map: Map<string, T>, rootSegment: string): void {
  const prefix = `${rootSegment}\u0000`;
  for (const k of [...map.keys()]) {
    if (k === rootSegment || k.startsWith(prefix)) map.delete(k);
  }
}

/**
 * The kernel's variables while `active`, read again each time the kernel
 * goes idle (after a run). Objects expand one level at a time, paged
 * (default 50 items) and optionally focused via breadcrumbs; supports
 * root and focused-collection filtering/sorting, sticky function hiding,
 * read-only expression evaluation, and pinned watch expressions (#1085, #1087).
 */
export function useVariables(
  kernel: DebugKernel | undefined,
  status: string | undefined,
  active: boolean,
) {
  const [state, setState] = useState<VariablesState>({ kind: 'no-kernel' });
  const stateRef = useRef(state);
  stateRef.current = state;

  const [expanded, setExpanded] = useState<Set<string>>(new Set());
  const expandedRef = useRef(expanded);
  expandedRef.current = expanded;

  const [history, setHistory] = useState<string[]>([]);

  const focusPathRef = useRef<string[]>([]);
  const capabilitiesRef = useRef<InspectorCapabilities>(NO_INSPECTOR_CAPABILITIES);
  const queryRef = useRef<VariablesQuery>(defaultVariablesQuery());
  const evalStateRef = useRef<EvalState | null>(null);
  const pinnedRef = useRef<PinnedExpression[]>([]);
  const pagesRef = useRef<Map<string, { start: number; pageSize: number }>>(new Map());
  const nodeSeqRef = useRef<Map<string, number>>(new Map());
  const filteredPathsRef = useRef<Set<string>>(new Set());
  const collectionFilterTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const lastKernelRef = useRef<DebugKernel | undefined>(kernel);
  // Results for an older kernel or refresh are dropped.
  const generation = useRef(0);
  // Bumped whenever a fresh `load()` commits (or resets) so in-flight page loads
  // started against a pre-refresh snapshot cannot overwrite newer children.
  const committedSnapRef = useRef(0);
  const evalSeqRef = useRef(0);
  const pinIdRef = useRef(0);
  const pinSeqRef = useRef<Map<string, number>>(new Map());

  const cancelCollectionFilterTimer = useCallback(() => {
    if (collectionFilterTimerRef.current !== null) {
      clearTimeout(collectionFilterTimerRef.current);
      collectionFilterTimerRef.current = null;
    }
  }, []);

  useEffect(() => () => cancelCollectionFilterTimer(), [cancelCollectionFilterTimer]);

  // Keep sticky hideFunctions synced across tabs and components (#1087).
  useEffect(
    () =>
      subscribeHideFunctions(hide => {
        if (queryRef.current.hideFunctions === hide) return;
        const nextQuery = { ...queryRef.current, hideFunctions: hide };
        queryRef.current = nextQuery;
        setState(s => (s.kind === 'ready' ? { ...s, query: nextQuery } : s));
      }),
    [],
  );

  // Reset per-kernel UI state when switching notebooks or after a kernel restart.
  useEffect(() => {
    if (lastKernelRef.current !== kernel) {
      lastKernelRef.current = kernel;
      cancelCollectionFilterTimer();
      committedSnapRef.current++;
      evalSeqRef.current++;
      expandedRef.current = new Set();
      setExpanded(new Set());
      focusPathRef.current = [];
      capabilitiesRef.current = NO_INSPECTOR_CAPABILITIES;
      queryRef.current = defaultVariablesQuery(queryRef.current.hideFunctions);
      evalStateRef.current = null;
      pinnedRef.current = [];
      pagesRef.current.clear();
      nodeSeqRef.current.clear();
      filteredPathsRef.current.clear();
      pinSeqRef.current.clear();
    }
  }, [kernel, cancelCollectionFilterTimer]);

  const loadNodePage = useCallback(
    async (
      node: VariableNode,
      start: number,
      pageSize: number,
      explicitQueryOpts?: ServerQueryOpts,
    ) => {
      if (!kernel || !node.variablesReference) return;
      const pk = key(node.path);
      const snap = committedSnapRef.current;
      const seq = (nodeSeqRef.current.get(pk) ?? 0) + 1;
      nodeSeqRef.current.set(pk, seq);
      const queryOpts =
        explicitQueryOpts ??
        serverQueryOptionsFor(
          node.path,
          focusPathRef.current,
          queryRef.current,
          capabilitiesRef.current,
        );
      setState(s =>
        s.kind === 'ready' ? updateVariableTree(s, node.path, n => ({ ...n, loading: true })) : s,
      );
      try {
        const { children, page } = await fetchNodePage(kernel, node, start, pageSize, queryOpts);
        if (snap !== committedSnapRef.current || nodeSeqRef.current.get(pk) !== seq) return;
        pagesRef.current.set(pk, { start: page.start, pageSize: page.pageSize });
        if (queryOpts) filteredPathsRef.current.add(pk);
        else filteredPathsRef.current.delete(pk);
        setState(s =>
          s.kind === 'ready'
            ? updateVariableTree(s, node.path, n => ({
                ...n,
                children,
                page,
                loading: false,
              }))
            : s,
        );
      } catch (e) {
        if (snap !== committedSnapRef.current || nodeSeqRef.current.get(pk) !== seq) return;
        setState({ kind: 'error', message: messageOf(e) });
      }
    },
    [kernel],
  );

  const load = useCallback(async () => {
    cancelCollectionFilterTimer();
    const mine = ++generation.current;
    if (!kernel) {
      committedSnapRef.current++;
      return setState({ kind: 'no-kernel' });
    }
    // Rows already shown stay until the new ones come.
    setState(s => (s.kind === 'ready' ? s : { kind: 'loading' }));
    try {
      if (!(await canListVariables(kernel))) {
        if (mine === generation.current) {
          committedSnapRef.current++;
          setState({ kind: 'unsupported' });
        }
        return;
      }
      const [top, capabilities] = await Promise.all([
        inspectVariables(kernel),
        capabilitiesOf(kernel),
      ]);
      if (mine !== generation.current) return;
      const nodes: VariableNode[] = top.map(v => ({ ...v, path: [v.name] }));

      const loadedPaths = new Set<string>();
      const nextFilteredPaths = new Set<string>();
      const prefixesOf = (path: string[]) => {
        const prefixes = new Set<string>();
        for (let i = 1; i <= path.length; i++) prefixes.add(key(path.slice(0, i)));
        return prefixes;
      };

      const fill = async (
        list: VariableNode[],
        focusPrefixes: Set<string>,
        activeFocusPath: string[],
      ) => {
        for (const node of list) {
          const pk = key(node.path);
          const wantsChildren = expandedRef.current.has(pk) || focusPrefixes.has(pk);
          if (!node.variablesReference || !wantsChildren) continue;
          if (!loadedPaths.has(pk)) {
            loadedPaths.add(pk);
            const stored = pagesRef.current.get(pk);
            const queryOpts = serverQueryOptionsFor(
              node.path,
              activeFocusPath,
              queryRef.current,
              capabilities,
            );
            const { children, page } = await fetchNodePage(
              kernel,
              node,
              stored?.start ?? 0,
              stored?.pageSize ?? DEFAULT_PAGE_SIZE,
              queryOpts,
            );
            if (mine !== generation.current) return;
            pagesRef.current.set(pk, { start: page.start, pageSize: page.pageSize });
            if (queryOpts) nextFilteredPaths.add(pk);
            node.children = children;
            node.page = page;
          }
          if (node.children) await fill(node.children, focusPrefixes, activeFocusPath);
        }
      };

      const initialFocus = focusPathRef.current;
      await fill(nodes, prefixesOf(initialFocus), initialFocus);
      if (mine !== generation.current) return;

      // Re-read focusPathRef after async fills so a user clicking Globals or
      // focusing one or more different containers while `load()` was in flight is respected.
      let activeFocus = focusPathRef.current;
      const attemptedFocus = new Set<string>();
      while (activeFocus.length > 0) {
        const fk = key(activeFocus);
        if (loadedPaths.has(fk) || attemptedFocus.has(fk)) break;
        attemptedFocus.add(fk);
        await fill(nodes, prefixesOf(activeFocus), activeFocus);
        if (mine !== generation.current) return;
        activeFocus = focusPathRef.current;
      }

      if (activeFocus.length > 0 && !nodeAt(nodes, activeFocus)?.variablesReference) {
        activeFocus = [];
        focusPathRef.current = [];
        queryRef.current = {
          ...queryRef.current,
          collectionFilter: '',
          collectionSortBy: 'natural',
          collectionSortDir: 'asc',
        };
      }

      // Auto-re-evaluate pinned watch expressions on kernel idle refresh (#1087).
      const refreshedById = new Map<string, PinnedExpression>();
      if (capabilities.pureEvaluate && pinnedRef.current.length > 0) {
        const snapshot = pinnedRef.current.map(p => ({ id: p.id, expression: p.expression }));
        for (const item of snapshot) {
          const res = await evaluateReadOnly(kernel, item.expression);
          if (mine !== generation.current) return;
          if (res.ok) {
            const pinRoot: VariableNode = {
              ...res.variable,
              path: [`${PIN_PATH_PREFIX}${item.id}`],
            };
            await fill([pinRoot], new Set(), []);
            if (mine !== generation.current) return;
            refreshedById.set(item.id, {
              id: item.id,
              expression: item.expression,
              node: pinRoot,
            });
          } else {
            refreshedById.set(item.id, {
              id: item.id,
              expression: item.expression,
              error: res.message,
              ...(res.hint ? { hint: res.hint } : {}),
              sideEffect: res.sideEffect,
            });
          }
        }
      }

      // Reconcile with live pinnedRef so unpins/adds during `load()` are never clobbered.
      const mergedPinned = pinnedRef.current.map(live => refreshedById.get(live.id) ?? live);
      pinnedRef.current = mergedPinned;
      for (const id of refreshedById.keys()) pinSeqRef.current.delete(id);

      committedSnapRef.current++;
      nodeSeqRef.current.clear();
      capabilitiesRef.current = capabilities;
      filteredPathsRef.current = nextFilteredPaths;
      setState({
        kind: 'ready',
        variables: nodes,
        capabilities,
        focusPath: activeFocus,
        query: { ...queryRef.current },
        evalState: evalStateRef.current,
        pinned: mergedPinned,
      });
    } catch (e) {
      if (mine === generation.current) {
        committedSnapRef.current++;
        setState({ kind: 'error', message: messageOf(e) });
      }
    }
  }, [kernel, cancelCollectionFilterTimer]);

  // On showing, on a new kernel, and when a run ends (the kernel goes idle).
  useEffect(() => {
    if (!active) {
      // Nothing is read while hidden, so the kernel may change unseen:
      // shown again, it says it is reading rather than keep old rows.
      cancelCollectionFilterTimer();
      generation.current++;
      committedSnapRef.current++;
      setState(s => (s.kind === 'loading' ? s : { kind: 'loading' }));
      return;
    }
    if (!kernel) {
      cancelCollectionFilterTimer();
      generation.current++;
      committedSnapRef.current++;
      setState({ kind: 'no-kernel' });
      return;
    }
    if (status && status !== 'idle') return;
    const timer = setTimeout(() => void load(), 150);
    return () => clearTimeout(timer);
  }, [active, kernel, status, load, cancelCollectionFilterTimer]);

  const toggle = useCallback(
    async (node: VariableNode) => {
      const pk = key(node.path);
      const next = new Set(expandedRef.current);
      if (next.has(pk)) {
        next.delete(pk);
        expandedRef.current = next;
        setExpanded(next);
        return;
      }
      next.add(pk);
      expandedRef.current = next;
      setExpanded(next);
      if (node.children || !kernel || !node.variablesReference) return;
      const stored = pagesRef.current.get(pk);
      await loadNodePage(node, stored?.start ?? 0, stored?.pageSize ?? DEFAULT_PAGE_SIZE);
    },
    [kernel, loadNodePage],
  );

  const setPage = useCallback(
    async (node: VariableNode, start: number, pageSize?: number) => {
      const pk = key(node.path);
      const size =
        pageSize ?? pagesRef.current.get(pk)?.pageSize ?? node.page?.pageSize ?? DEFAULT_PAGE_SIZE;
      await loadNodePage(node, start, size);
    },
    [loadNodePage],
  );

  const focus = useCallback(
    async (path: string[], node?: VariableNode) => {
      if (isSyntheticVariablePath(path)) return;
      cancelCollectionFilterTimer();
      const prevFocus = focusPathRef.current;
      const prevKey = prevFocus.length > 0 ? key(prevFocus) : null;
      const nextKey = path.length > 0 ? key(path) : null;
      const focusChanged = prevKey !== nextKey;

      focusPathRef.current = path;
      let nextQuery = queryRef.current;
      if (focusChanged) {
        nextQuery = {
          ...queryRef.current,
          collectionFilter: '',
          collectionSortBy: 'natural',
          collectionSortDir: 'asc',
        };
        queryRef.current = nextQuery;
      }

      const prevWasFiltered =
        focusChanged && prevKey !== null && filteredPathsRef.current.has(prevKey);
      let reloadPrevNode: VariableNode | undefined;
      if (prevWasFiltered && prevKey !== null) {
        filteredPathsRef.current.delete(prevKey);
        pagesRef.current.delete(prevKey);
        const current = stateRef.current;
        if (current.kind === 'ready') {
          const prevNode = nodeAt(current.variables, prevFocus);
          if (prevNode && expandedRef.current.has(prevKey)) reloadPrevNode = prevNode;
        }
      }

      setState(s => {
        if (s.kind !== 'ready') return s;
        let variables = s.variables;
        if (prevWasFiltered && !reloadPrevNode) {
          variables = withNode(variables, prevFocus, n => ({
            ...n,
            children: undefined,
            page: undefined,
          }));
        }
        return { ...s, variables, focusPath: path, query: nextQuery };
      });

      if (reloadPrevNode) {
        void loadNodePage(reloadPrevNode, 0, DEFAULT_PAGE_SIZE, undefined);
      }

      if (!path.length || !node || !node.variablesReference) return;
      const pk = key(node.path);
      const shouldReload = !node.children || (focusChanged && prevWasFiltered && prevKey === pk);
      if (!shouldReload) return;
      const stored = pagesRef.current.get(pk);
      await loadNodePage(node, stored?.start ?? 0, stored?.pageSize ?? DEFAULT_PAGE_SIZE);
    },
    [loadNodePage, cancelCollectionFilterTimer],
  );

  const setRootFilter = useCallback((rootFilter: string) => {
    const nextQuery = { ...queryRef.current, rootFilter };
    queryRef.current = nextQuery;
    setState(s => (s.kind === 'ready' ? { ...s, query: nextQuery } : s));
  }, []);

  const setRootSort = useCallback((rootSort: RootSort) => {
    const nextQuery = { ...queryRef.current, rootSort };
    queryRef.current = nextQuery;
    setState(s => (s.kind === 'ready' ? { ...s, query: nextQuery } : s));
  }, []);

  const setHideFunctions = useCallback((hide: boolean) => {
    setHideFunctionsEnabled(hide);
  }, []);

  const fetchFocusedWithCurrentQuery = useCallback(() => {
    const current = stateRef.current;
    const activeFocus = focusPathRef.current;
    if (current.kind !== 'ready' || !activeFocus.length) return;
    const focused = nodeAt(current.variables, activeFocus);
    if (!focused?.variablesReference) return;
    const fk = key(focused.path);
    const pageSize =
      pagesRef.current.get(fk)?.pageSize ?? focused.page?.pageSize ?? DEFAULT_PAGE_SIZE;
    pagesRef.current.set(fk, { start: 0, pageSize });
    void loadNodePage(focused, 0, pageSize);
  }, [loadNodePage]);

  const setCollectionFilter = useCallback(
    (collectionFilter: string) => {
      cancelCollectionFilterTimer();
      const nextQuery = { ...queryRef.current, collectionFilter };
      queryRef.current = nextQuery;
      setState(s => (s.kind === 'ready' ? { ...s, query: nextQuery } : s));
      if (!capabilitiesRef.current.filter || !focusPathRef.current.length) return;
      collectionFilterTimerRef.current = setTimeout(() => {
        collectionFilterTimerRef.current = null;
        fetchFocusedWithCurrentQuery();
      }, COLLECTION_FILTER_DEBOUNCE_MS);
    },
    [cancelCollectionFilterTimer, fetchFocusedWithCurrentQuery],
  );

  const setCollectionSort = useCallback(
    (collectionSortBy: CollectionSortBy, collectionSortDir: SortDir = 'asc') => {
      cancelCollectionFilterTimer();
      const nextQuery = { ...queryRef.current, collectionSortBy, collectionSortDir };
      queryRef.current = nextQuery;
      setState(s => (s.kind === 'ready' ? { ...s, query: nextQuery } : s));
      if (!capabilitiesRef.current.sort || !focusPathRef.current.length) return;
      fetchFocusedWithCurrentQuery();
    },
    [cancelCollectionFilterTimer, fetchFocusedWithCurrentQuery],
  );

  const evaluate = useCallback(
    async (expression: string) => {
      const trimmed = expression.trim();
      if (!trimmed || !kernel) return;
      if (!capabilitiesRef.current.pureEvaluate) {
        const unsupported: EvalState = {
          kind: 'error',
          expression: trimmed,
          message: 'Read-only expression evaluation is not supported by this kernel.',
          sideEffect: false,
        };
        evalStateRef.current = unsupported;
        setState(s => (s.kind === 'ready' ? { ...s, evalState: unsupported } : s));
        return;
      }

      setHistory(prev => {
        if (prev[prev.length - 1] === trimmed) return prev;
        const next = [...prev, trimmed];
        return next.length > MAX_HISTORY ? next.slice(next.length - MAX_HISTORY) : next;
      });

      const seq = ++evalSeqRef.current;
      const snapKernel = kernel;
      const loading: EvalState = { kind: 'loading', expression: trimmed };
      evalStateRef.current = loading;
      setState(s => (s.kind === 'ready' ? { ...s, evalState: loading } : s));

      const res = await evaluateReadOnly(kernel, trimmed);
      if (seq !== evalSeqRef.current || lastKernelRef.current !== snapKernel) return;

      const cleanedExpanded = dropPathsUnder(expandedRef.current, EVAL_PATH_ROOT);
      if (cleanedExpanded !== expandedRef.current) {
        expandedRef.current = cleanedExpanded;
        setExpanded(cleanedExpanded);
      }
      deleteMapKeysUnder(pagesRef.current, EVAL_PATH_ROOT);
      deleteMapKeysUnder(nodeSeqRef.current, EVAL_PATH_ROOT);

      const nextEval: EvalState = res.ok
        ? {
            kind: 'result',
            expression: trimmed,
            node: { ...res.variable, path: [EVAL_PATH_ROOT] },
          }
        : {
            kind: 'error',
            expression: trimmed,
            message: res.message,
            ...(res.hint ? { hint: res.hint } : {}),
            sideEffect: res.sideEffect,
          };
      evalStateRef.current = nextEval;
      setState(s => (s.kind === 'ready' ? { ...s, evalState: nextEval } : s));
    },
    [kernel],
  );

  const dismissEval = useCallback(() => {
    evalSeqRef.current++;
    evalStateRef.current = null;
    const cleanedExpanded = dropPathsUnder(expandedRef.current, EVAL_PATH_ROOT);
    if (cleanedExpanded !== expandedRef.current) {
      expandedRef.current = cleanedExpanded;
      setExpanded(cleanedExpanded);
    }
    deleteMapKeysUnder(pagesRef.current, EVAL_PATH_ROOT);
    deleteMapKeysUnder(nodeSeqRef.current, EVAL_PATH_ROOT);
    setState(s => (s.kind === 'ready' ? { ...s, evalState: null } : s));
  }, []);

  const pinExpression = useCallback(
    async (expression: string): Promise<boolean> => {
      const trimmed = expression.trim();
      if (!trimmed || !kernel || !capabilitiesRef.current.pureEvaluate) return false;
      const existing = pinnedRef.current.find(p => p.expression === trimmed);
      if (existing && !existing.error && existing.node) return true;
      if (!existing && pinnedRef.current.length >= MAX_PINNED) return false;

      const id = existing ? existing.id : String(++pinIdRef.current);
      const seq = (pinSeqRef.current.get(id) ?? 0) + 1;
      pinSeqRef.current.set(id, seq);
      const snapKernel = kernel;

      const nextList: PinnedExpression[] = existing
        ? pinnedRef.current.map(p => (p.id === id ? { ...p, loading: true } : p))
        : [...pinnedRef.current, { id, expression: trimmed, loading: true }];
      pinnedRef.current = nextList;
      setState(s => (s.kind === 'ready' ? { ...s, pinned: nextList } : s));

      const res = await evaluateReadOnly(kernel, trimmed);
      if (
        lastKernelRef.current !== snapKernel ||
        pinSeqRef.current.get(id) !== seq ||
        !pinnedRef.current.some(p => p.id === id)
      ) {
        return false;
      }

      const rootSegment = `${PIN_PATH_PREFIX}${id}`;
      const updated: PinnedExpression = res.ok
        ? { id, expression: trimmed, node: { ...res.variable, path: [rootSegment] } }
        : {
            id,
            expression: trimmed,
            error: res.message,
            ...(res.hint ? { hint: res.hint } : {}),
            sideEffect: res.sideEffect,
          };
      const committed = pinnedRef.current.map(p => (p.id === id ? updated : p));
      pinnedRef.current = committed;
      setState(s => (s.kind === 'ready' ? { ...s, pinned: committed } : s));
      return true;
    },
    [kernel],
  );

  const unpinExpression = useCallback((id: string): boolean => {
    if (!pinnedRef.current.some(p => p.id === id)) return false;
    pinSeqRef.current.delete(id);
    const rootSegment = `${PIN_PATH_PREFIX}${id}`;
    const cleanedExpanded = dropPathsUnder(expandedRef.current, rootSegment);
    if (cleanedExpanded !== expandedRef.current) {
      expandedRef.current = cleanedExpanded;
      setExpanded(cleanedExpanded);
    }
    deleteMapKeysUnder(pagesRef.current, rootSegment);
    deleteMapKeysUnder(nodeSeqRef.current, rootSegment);
    const nextList = pinnedRef.current.filter(p => p.id !== id);
    pinnedRef.current = nextList;
    setState(s => (s.kind === 'ready' ? { ...s, pinned: nextList } : s));
    return true;
  }, []);

  const isExpanded = useCallback((node: VariableNode) => expanded.has(key(node.path)), [expanded]);

  return {
    state,
    expanded: isExpanded,
    history,
    toggle,
    setPage,
    focus,
    setRootFilter,
    setRootSort,
    setHideFunctions,
    setCollectionFilter,
    setCollectionSort,
    evaluate,
    dismissEval,
    pinExpression,
    unpinExpression,
    refresh: load,
  };
}

/** The node at `path` in `nodes`, or undefined. Pure. */
export function nodeAt(nodes: VariableNode[], path: string[]): VariableNode | undefined {
  if (!path.length) return undefined;
  const node = nodes.find(n => n.name === path[0]);
  if (!node || path.length === 1) return node;
  return nodeAt(node.children ?? [], path.slice(1));
}

/** `nodes` with the node at `path` transformed by `update`. Pure. */
export function withNode(
  nodes: VariableNode[],
  path: string[],
  update: (node: VariableNode) => VariableNode,
): VariableNode[] {
  return nodes.map(n => {
    if (n.name !== path[0]) return n;
    if (path.length === 1) return update(n);
    return { ...n, children: withNode(n.children ?? [], path.slice(1), update) };
  });
}

/** `nodes` with the node at `path` given `children`. Pure. */
export function withChildren(
  nodes: VariableNode[],
  path: string[],
  children: VariableNode[],
): VariableNode[] {
  return withNode(nodes, path, n => ({ ...n, children }));
}

export { NO_INSPECTOR_CAPABILITIES };
