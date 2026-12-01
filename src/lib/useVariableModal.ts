import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  type CollectionSortBy,
  type DebugKernel,
  type ExtractedRichContent,
  type InspectorCapabilities,
  MODAL_DEFAULT_PAGE_SIZE,
  type SortDir,
  type Variable,
  type VariableModalView,
  childVariablesPage,
  defaultModalView,
  evaluateReadOnly,
  extractRichContent,
  filterAndSortCollectionClient,
  inspectVariables,
  isSyntheticVariablePath,
  modalViewAvailability,
  richInspectVariable,
  variableTotal,
} from './variables';
import { messageOf } from './problems';
import { type VariableNode, type VariablePageInfo, withNode } from './useVariables';

const FILTER_DEBOUNCE_MS = 150;
const key = (path: readonly string[]) => path.join('\u0000');

export type ModalPageInfo = VariablePageInfo & {
  /** True when the kernel did not report an exact total and more pages may exist. */
  hasMore: boolean;
  /** True when `total` is an exact known total (vs lower-bound estimate). */
  totalKnown: boolean;
};

type FetchPageResult = {
  children: VariableNode[];
  page: ModalPageInfo;
};

async function fetchModalNodePage(
  kernel: DebugKernel,
  parent: Variable,
  parentPath: string[],
  start: number,
  pageSize: number,
  queryOpts?: { query?: string; sortBy?: CollectionSortBy; sortDir?: SortDir },
): Promise<FetchPageResult> {
  const safeSize = Math.max(1, pageSize);
  const rawStart = Math.max(0, start);
  const isFiltered = Boolean(queryOpts?.query?.trim());
  const fallbackTotal = isFiltered ? undefined : variableTotal(parent);
  const reqStart =
    fallbackTotal !== undefined
      ? fallbackTotal <= 0
        ? 0
        : rawStart >= fallbackTotal
          ? Math.floor((fallbackTotal - 1) / safeSize) * safeSize
          : rawStart
      : rawStart;
  const reply = await childVariablesPage(kernel, parent.variablesReference, {
    start: reqStart,
    count: safeSize,
    ...queryOpts,
  });
  const total = reply.totalMatched ?? reply.total ?? fallbackTotal;
  const unfilteredTotal =
    isFiltered && reply.total !== undefined && reply.totalMatched !== undefined
      ? reply.total
      : undefined;

  if (reply.variables.length === 0 && reqStart > 0 && total !== undefined && total <= reqStart) {
    const clampedStart = total <= 0 ? 0 : Math.floor((total - 1) / safeSize) * safeSize;
    if (clampedStart !== reqStart) {
      const retry = await childVariablesPage(kernel, parent.variablesReference, {
        start: clampedStart,
        count: safeSize,
        ...queryOpts,
      });
      const retryTotal = retry.totalMatched ?? retry.total ?? total;
      const retryUnfiltered =
        isFiltered && retry.total !== undefined && retry.totalMatched !== undefined
          ? retry.total
          : unfilteredTotal;
      return buildModalPage(
        parentPath,
        retry.variables,
        clampedStart,
        safeSize,
        retryTotal,
        retryUnfiltered,
        retry.truncated,
      );
    }
  }

  return buildModalPage(
    parentPath,
    reply.variables,
    reqStart,
    safeSize,
    total,
    unfilteredTotal,
    reply.truncated,
  );
}

function buildModalPage(
  parentPath: string[],
  variables: Variable[],
  reqStart: number,
  safeSize: number,
  total: number | undefined,
  unfilteredTotal: number | undefined,
  truncated: boolean | undefined,
): FetchPageResult {
  const clientSlice = variables.length > safeSize;
  let shown: Variable[];
  let actualStart = reqStart;
  let actualTotal = total;
  let totalKnown = total !== undefined;
  if (clientSlice) {
    actualTotal = variables.length;
    totalKnown = true;
    if (actualStart >= variables.length) {
      actualStart = Math.floor((variables.length - 1) / safeSize) * safeSize;
    }
    shown = variables.slice(actualStart, actualStart + safeSize);
  } else {
    shown = variables;
    if (actualTotal === undefined) {
      actualTotal = actualStart + shown.length;
      if (shown.length < safeSize) totalKnown = true;
    }
  }
  const hasMore = totalKnown ? actualStart + shown.length < actualTotal : shown.length >= safeSize;
  const children: VariableNode[] = shown.map(v => ({ ...v, path: [...parentPath, v.name] }));
  const page: ModalPageInfo = {
    start: actualStart,
    pageSize: safeSize,
    count: shown.length,
    total: actualTotal,
    ...(unfilteredTotal !== undefined ? { unfilteredTotal } : {}),
    ...(truncated || (!totalKnown && hasMore) ? { truncated: true } : {}),
    hasMore,
    totalKnown,
  };
  return { children, page };
}

export type ModalFallbackMode = 'both' | 'filter' | 'sort' | null;

export type UseVariableModalOptions = {
  kernel: DebugKernel | undefined;
  capabilities: InspectorCapabilities;
  initialVariable: Variable;
  rootPath: readonly string[];
};

/**
 * Independent state machine for the Phase 4 expanded variable modal viewer (#1105).
 * Manages breadcrumb drill-in, wider paging (100 default; 50/100/250), server-side
 * or client-fallback filtering/sorting, Tree inline expansion, lazy `richInspectVariables`
 * loading, and live refresh isolated from the sidebar's `useVariables` state.
 */
export function useVariableModal({
  kernel,
  capabilities,
  initialVariable,
  rootPath,
}: UseVariableModalOptions) {
  const [trail, setTrail] = useState<Variable[]>(() => [initialVariable]);
  const [view, setView] = useState<VariableModalView>(() => defaultModalView(initialVariable));
  const [filter, setFilterState] = useState('');
  const [sortBy, setSortByState] = useState<CollectionSortBy>('natural');
  const [sortDir, setSortDirState] = useState<SortDir>('asc');
  const [pageSize, setPageSizeState] = useState<number>(MODAL_DEFAULT_PAGE_SIZE);
  const [items, setItems] = useState<VariableNode[]>([]);
  const [page, setPage] = useState<ModalPageInfo | null>(null);
  const [loading, setLoading] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [expanded, setExpanded] = useState<Set<string>>(() => new Set());
  const [richStatus, setRichStatus] = useState<'idle' | 'loading' | 'ready'>('idle');
  const [richContent, setRichContent] = useState<ExtractedRichContent>(() =>
    extractRichContent(null, initialVariable.value),
  );

  const active = trail[trail.length - 1] ?? initialVariable;
  const activeRef = useRef(active);
  activeRef.current = active;
  const trailRef = useRef(trail);
  trailRef.current = trail;
  const viewRef = useRef(view);
  viewRef.current = view;
  const filterRef = useRef(filter);
  filterRef.current = filter;
  const sortByRef = useRef(sortBy);
  sortByRef.current = sortBy;
  const sortDirRef = useRef(sortDir);
  sortDirRef.current = sortDir;
  const pageSizeRef = useRef(pageSize);
  pageSizeRef.current = pageSize;
  const expandedRef = useRef(expanded);
  expandedRef.current = expanded;

  const sessionSeqRef = useRef(0);
  const pageSeqRef = useRef(0);
  const nextTreeSeqRef = useRef(0);
  const treeSeqRef = useRef<Map<string, number>>(new Map());
  const treePagesRef = useRef<Map<string, { start: number; pageSize: number }>>(new Map());
  const richSeqRef = useRef(0);
  const richLoadedForSeqRef = useRef(-1);
  const filterTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  const cancelFilterTimer = useCallback(() => {
    if (filterTimerRef.current !== null) {
      clearTimeout(filterTimerRef.current);
      filterTimerRef.current = null;
    }
  }, []);

  useEffect(() => () => cancelFilterTimer(), [cancelFilterTimer]);

  const serverQueryFor = useCallback(
    (q: string, by: CollectionSortBy, dir: SortDir) => {
      const trimmed = q.trim();
      const useFilter = capabilities.filter && trimmed.length > 0;
      const useSort = capabilities.sort && by !== 'natural';
      if (!useFilter && !useSort) return undefined;
      return {
        ...(useFilter ? { query: trimmed } : {}),
        ...(useSort ? { sortBy: by, sortDir: dir } : {}),
      };
    },
    [capabilities.filter, capabilities.sort],
  );

  const loadPage = useCallback(
    async (
      target: Variable,
      nextStart: number,
      nextSize: number,
      q: string,
      by: CollectionSortBy,
      dir: SortDir,
      sessionSeq: number,
    ) => {
      if (!kernel || target.variablesReference <= 0) {
        setItems([]);
        setPage(null);
        setLoading(false);
        return;
      }
      const seq = ++pageSeqRef.current;
      treeSeqRef.current.clear();
      treePagesRef.current.clear();
      expandedRef.current = new Set();
      setExpanded(new Set());
      setLoading(true);
      setError(null);
      const queryOpts = serverQueryFor(q, by, dir);
      try {
        const res = await fetchModalNodePage(kernel, target, [], nextStart, nextSize, queryOpts);
        if (sessionSeq !== sessionSeqRef.current || seq !== pageSeqRef.current) return;
        setItems(res.children);
        setPage(res.page);
        setLoading(false);
      } catch (e) {
        if (sessionSeq !== sessionSeqRef.current || seq !== pageSeqRef.current) return;
        // Self-heal if an ancestor or eval-group reference was evicted after kernel runs.
        if (capabilities.pureEvaluate && target.evaluateName?.trim()) {
          const recovered = await evaluateReadOnly(kernel, target.evaluateName);
          if (sessionSeq !== sessionSeqRef.current || seq !== pageSeqRef.current) return;
          if (recovered.ok && recovered.variable.variablesReference > 0) {
            const freshTarget: Variable = {
              ...target,
              ...recovered.variable,
              name: target.name,
              evaluateName: target.evaluateName,
            };
            setTrail(prev =>
              prev.length > 0 ? [...prev.slice(0, -1), freshTarget] : [freshTarget],
            );
            try {
              const retry = await fetchModalNodePage(
                kernel,
                freshTarget,
                [],
                nextStart,
                nextSize,
                queryOpts,
              );
              if (sessionSeq !== sessionSeqRef.current || seq !== pageSeqRef.current) return;
              setItems(retry.children);
              setPage(retry.page);
              setLoading(false);
              return;
            } catch (retryErr) {
              if (sessionSeq !== sessionSeqRef.current || seq !== pageSeqRef.current) return;
              setError(messageOf(retryErr));
              setLoading(false);
              return;
            }
          }
        }
        setError(messageOf(e));
        setLoading(false);
      }
    },
    [kernel, capabilities.pureEvaluate, serverQueryFor],
  );

  const loadRich = useCallback(
    async (target: Variable, sessionSeq: number) => {
      const seq = ++richSeqRef.current;
      richLoadedForSeqRef.current = sessionSeq;
      if (!kernel || !target.evaluateName?.trim()) {
        setRichContent(extractRichContent(null, target.value));
        setRichStatus('ready');
        return;
      }
      setRichStatus('loading');
      const bundle = await richInspectVariable(kernel, target.evaluateName);
      if (sessionSeq !== sessionSeqRef.current || seq !== richSeqRef.current) return;
      setRichContent(extractRichContent(bundle, target.value));
      setRichStatus('ready');
    },
    [kernel],
  );

  // Open / re-initialize when initialVariable or kernel changes.
  // When `capabilities.pureEvaluate` and `evaluateName` are available, also acquire an
  // eval-group ref so subsequent sidebar `inspectVariables` refreshes cannot invalidate it.
  useEffect(() => {
    cancelFilterTimer();
    const session = ++sessionSeqRef.current;
    pageSeqRef.current++;
    richSeqRef.current++;
    richLoadedForSeqRef.current = -1;
    treeSeqRef.current.clear();
    treePagesRef.current.clear();
    expandedRef.current = new Set();
    setExpanded(new Set());
    filterRef.current = '';
    sortByRef.current = 'natural';
    sortDirRef.current = 'asc';
    pageSizeRef.current = MODAL_DEFAULT_PAGE_SIZE;
    setFilterState('');
    setSortByState('natural');
    setSortDirState('asc');
    setPageSizeState(MODAL_DEFAULT_PAGE_SIZE);
    setError(null);
    setNotice(null);
    setItems([]);
    setPage(null);
    setLoading(Boolean(kernel && initialVariable.variablesReference > 0));
    setTrail([initialVariable]);
    const initialView = defaultModalView(initialVariable);
    setView(initialView);
    setRichContent(extractRichContent(null, initialVariable.value));
    setRichStatus('idle');

    let cancelled = false;
    const bootstrap = async () => {
      let target = initialVariable;
      if (
        kernel &&
        capabilities.pureEvaluate &&
        initialVariable.evaluateName?.trim() &&
        initialVariable.variablesReference > 0
      ) {
        const isolated = await evaluateReadOnly(kernel, initialVariable.evaluateName);
        if (cancelled || session !== sessionSeqRef.current) return;
        if (isolated.ok && isolated.variable.variablesReference > 0) {
          target = {
            ...initialVariable,
            ...isolated.variable,
            name: initialVariable.name,
            evaluateName: initialVariable.evaluateName,
          };
          setTrail([target]);
        }
      }
      if (cancelled || session !== sessionSeqRef.current) return;
      if (target.variablesReference > 0) {
        void loadPage(target, 0, MODAL_DEFAULT_PAGE_SIZE, '', 'natural', 'asc', session);
      } else {
        setLoading(false);
      }
      if (
        initialView === 'raw' ||
        target.collectionKind === 'table' ||
        target.variablesReference <= 0
      ) {
        void loadRich(target, session);
      }
    };
    void bootstrap();
    return () => {
      cancelled = true;
    };
    // Intentionally reset only on a newly opened root target or kernel change.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [kernel, initialVariable]);

  // Lazily load rich/raw representation when switching to Raw view on an active target.
  useEffect(() => {
    if (view !== 'raw') return;
    if (richLoadedForSeqRef.current === sessionSeqRef.current) return;
    void loadRich(activeRef.current, sessionSeqRef.current);
  }, [view, loadRich]);

  const navigateTo = useCallback(
    (nextTrail: Variable[]) => {
      const target = nextTrail[nextTrail.length - 1];
      if (!target) return;
      cancelFilterTimer();
      const session = ++sessionSeqRef.current;
      pageSeqRef.current++;
      richSeqRef.current++;
      richLoadedForSeqRef.current = -1;
      treeSeqRef.current.clear();
      treePagesRef.current.clear();
      expandedRef.current = new Set();
      setExpanded(new Set());
      filterRef.current = '';
      sortByRef.current = 'natural';
      sortDirRef.current = 'asc';
      setFilterState('');
      setSortByState('natural');
      setSortDirState('asc');
      setError(null);
      setNotice(null);
      setItems([]);
      setPage(null);
      setTrail(nextTrail);
      const nextView = defaultModalView(target);
      setView(nextView);
      setRichContent(extractRichContent(null, target.value));
      setRichStatus('idle');
      if (target.variablesReference > 0) {
        void loadPage(target, 0, pageSizeRef.current, '', 'natural', 'asc', session);
      }
      if (
        nextView === 'raw' ||
        target.collectionKind === 'table' ||
        target.variablesReference <= 0
      ) {
        void loadRich(target, session);
      }
    },
    [cancelFilterTimer, loadPage, loadRich],
  );

  const drillInto = useCallback(
    (child: Variable) => {
      navigateTo([...trailRef.current, child]);
    },
    [navigateTo],
  );

  const jumpToBreadcrumb = useCallback(
    (index: number) => {
      if (index < 0 || index >= trailRef.current.length - 1) return;
      navigateTo(trailRef.current.slice(0, index + 1));
    },
    [navigateTo],
  );

  const setFilter = useCallback(
    (next: string) => {
      cancelFilterTimer();
      filterRef.current = next;
      setFilterState(next);
      if (!capabilities.filter || activeRef.current.variablesReference <= 0) return;
      const session = sessionSeqRef.current;
      filterTimerRef.current = setTimeout(() => {
        filterTimerRef.current = null;
        if (session !== sessionSeqRef.current) return;
        void loadPage(
          activeRef.current,
          0,
          pageSizeRef.current,
          filterRef.current,
          sortByRef.current,
          sortDirRef.current,
          session,
        );
      }, FILTER_DEBOUNCE_MS);
    },
    [cancelFilterTimer, capabilities.filter, loadPage],
  );

  const setSort = useCallback(
    (by: CollectionSortBy, dir: SortDir = 'asc') => {
      cancelFilterTimer();
      sortByRef.current = by;
      sortDirRef.current = dir;
      setSortByState(by);
      setSortDirState(dir);
      if (!capabilities.sort || activeRef.current.variablesReference <= 0) return;
      void loadPage(
        activeRef.current,
        0,
        pageSizeRef.current,
        filterRef.current,
        by,
        dir,
        sessionSeqRef.current,
      );
    },
    [cancelFilterTimer, capabilities.sort, loadPage],
  );

  const cycleColumnSort = useCallback(
    (column: 'key' | 'value') => {
      if (sortByRef.current !== column) {
        setSort(column, 'asc');
      } else if (sortDirRef.current === 'asc') {
        setSort(column, 'desc');
      } else {
        setSort('natural', 'asc');
      }
    },
    [setSort],
  );

  const goToPage = useCallback(
    (nextStart: number, nextSize?: number) => {
      cancelFilterTimer();
      const size = Math.max(1, nextSize ?? pageSizeRef.current);
      const start =
        nextSize !== undefined && nextSize !== pageSizeRef.current ? 0 : Math.max(0, nextStart);
      pageSizeRef.current = size;
      setPageSizeState(size);
      void loadPage(
        activeRef.current,
        start,
        size,
        filterRef.current,
        sortByRef.current,
        sortDirRef.current,
        sessionSeqRef.current,
      );
    },
    [cancelFilterTimer, loadPage],
  );

  const loadTreeNodePage = useCallback(
    async (node: VariableNode, start: number, nextSize: number) => {
      if (!kernel || node.variablesReference <= 0) return;
      const pk = key(node.path);
      const session = sessionSeqRef.current;
      const pageSeq = pageSeqRef.current;
      const seq = ++nextTreeSeqRef.current;
      treeSeqRef.current.set(pk, seq);
      setItems(prev => withNode(prev, node.path, n => ({ ...n, loading: true })));
      try {
        const { children, page: childPage } = await fetchModalNodePage(
          kernel,
          node,
          node.path,
          start,
          nextSize,
        );
        if (
          session !== sessionSeqRef.current ||
          pageSeq !== pageSeqRef.current ||
          treeSeqRef.current.get(pk) !== seq
        ) {
          return;
        }
        treePagesRef.current.set(pk, { start: childPage.start, pageSize: childPage.pageSize });
        setItems(prev =>
          withNode(prev, node.path, n => ({
            ...n,
            children,
            page: childPage,
            loading: false,
          })),
        );
      } catch (e) {
        if (
          session !== sessionSeqRef.current ||
          pageSeq !== pageSeqRef.current ||
          treeSeqRef.current.get(pk) !== seq
        ) {
          return;
        }
        setItems(prev => withNode(prev, node.path, n => ({ ...n, loading: false })));
        setError(messageOf(e));
      }
    },
    [kernel],
  );

  const toggleTreeNode = useCallback(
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
      if (node.children || !kernel || node.variablesReference <= 0) return;
      const stored = treePagesRef.current.get(pk);
      await loadTreeNodePage(node, stored?.start ?? 0, stored?.pageSize ?? pageSizeRef.current);
    },
    [kernel, loadTreeNodePage],
  );

  const setTreeNodePage = useCallback(
    async (node: VariableNode, start: number, nextSize?: number) => {
      const pk = key(node.path);
      const size =
        nextSize ??
        treePagesRef.current.get(pk)?.pageSize ??
        node.page?.pageSize ??
        pageSizeRef.current;
      await loadTreeNodePage(node, start, size);
    },
    [loadTreeNodePage],
  );

  const refresh = useCallback(async () => {
    if (!kernel) return;
    cancelFilterTimer();
    const session = ++sessionSeqRef.current;
    pageSeqRef.current++;
    richSeqRef.current++;
    richLoadedForSeqRef.current = -1;
    setRefreshing(true);
    setError(null);
    setNotice(null);

    const current = activeRef.current;
    let resolved: Variable | null = null;
    let nextTrail: Variable[] | null = null;
    let sideEffectError: string | null = null;
    try {
      let needPathWalk = true;
      if (capabilities.pureEvaluate && current.evaluateName?.trim()) {
        const res = await evaluateReadOnly(kernel, current.evaluateName);
        if (session !== sessionSeqRef.current) return;
        if (res.ok) {
          resolved = {
            ...res.variable,
            name: current.name,
            evaluateName: current.evaluateName,
          };
          nextTrail = [...trailRef.current.slice(0, -1), resolved];
          needPathWalk = false;
        } else if (res.sideEffect) {
          sideEffectError = res.message;
        } else {
          needPathWalk = false;
        }
      }
      if (needPathWalk && rootPath.length > 0 && !isSyntheticVariablePath(rootPath)) {
        const globals = await inspectVariables(kernel);
        if (session !== sessionSeqRef.current) return;
        let cursor = globals.find(v => v.name === rootPath[0]);
        for (let i = 1; i < rootPath.length && cursor && cursor.variablesReference > 0; i++) {
          const kids = await childVariablesPage(kernel, cursor.variablesReference, {
            start: 0,
            count: MODAL_DEFAULT_PAGE_SIZE,
          });
          if (session !== sessionSeqRef.current) return;
          cursor = kids.variables.find(v => v.name === rootPath[i]);
        }
        if (cursor) {
          const rebuilt: Variable[] = [cursor];
          const drilledNames = trailRef.current.slice(1).map(v => v.name);
          let allFound = true;
          for (const seg of drilledNames) {
            if (!cursor || cursor.variablesReference <= 0) {
              allFound = false;
              break;
            }
            const kids = await childVariablesPage(kernel, cursor.variablesReference, {
              start: 0,
              count: MODAL_DEFAULT_PAGE_SIZE,
            });
            if (session !== sessionSeqRef.current) return;
            const child = kids.variables.find(v => v.name === seg);
            if (!child) {
              allFound = false;
              break;
            }
            rebuilt.push(child);
            cursor = child;
          }
          if (allFound) {
            nextTrail = rebuilt;
            resolved = rebuilt[rebuilt.length - 1] ?? null;
          }
        }
      }
    } catch (e) {
      if (session !== sessionSeqRef.current) return;
      setRefreshing(false);
      setError(messageOf(e));
      return;
    }

    if (session !== sessionSeqRef.current) return;
    if (!resolved || !nextTrail) {
      setRefreshing(false);
      if (sideEffectError) {
        setError(sideEffectError);
      } else {
        setNotice(`${current.name} is no longer defined in this kernel.`);
      }
      return;
    }

    setTrail(nextTrail);
    setRefreshing(false);

    if (resolved.variablesReference > 0) {
      void loadPage(
        resolved,
        0,
        pageSizeRef.current,
        filterRef.current,
        sortByRef.current,
        sortDirRef.current,
        session,
      );
    } else {
      setItems([]);
      setPage(null);
      setView('raw');
    }
    if (
      viewRef.current === 'raw' ||
      resolved.collectionKind === 'table' ||
      resolved.variablesReference <= 0
    ) {
      void loadRich(resolved, session);
    }
  }, [kernel, capabilities.pureEvaluate, rootPath, cancelFilterTimer, loadPage, loadRich]);

  const availability = useMemo(
    () => modalViewAvailability(active, Boolean(richContent.tableResource)),
    [active, richContent.tableResource],
  );

  // Client-side filter/sort fallback when kernel does not advertise server-side filter/sort.
  const clientFallbackMode: ModalFallbackMode = useMemo(() => {
    if (!page || active.variablesReference <= 0) return null;
    const isMultiPage = page.hasMore || page.start > 0;
    if (!isMultiPage) return null;
    const missingFilter = !capabilities.filter && filter.trim().length > 0;
    const missingSort = !capabilities.sort && sortBy !== 'natural';
    if (missingFilter && missingSort) return 'both';
    if (missingFilter) return 'filter';
    if (missingSort) return 'sort';
    return null;
  }, [page, active.variablesReference, capabilities.filter, capabilities.sort, filter, sortBy]);

  const visibleItems = useMemo(() => {
    const applyFilter = !capabilities.filter && filter.trim().length > 0;
    const applySort = !capabilities.sort && sortBy !== 'natural';
    if (!applyFilter && !applySort) return items;
    return filterAndSortCollectionClient(items, {
      ...(applyFilter ? { query: filter } : {}),
      ...(applySort ? { sortBy, sortDir } : { sortBy: 'natural' }),
    });
  }, [items, capabilities.filter, capabilities.sort, filter, sortBy, sortDir]);

  const isExpanded = useCallback((node: VariableNode) => expanded.has(key(node.path)), [expanded]);

  return {
    trail,
    active,
    view,
    setView,
    availability,
    filter,
    setFilter,
    sortBy,
    sortDir,
    setSort,
    cycleColumnSort,
    pageSize,
    items: visibleItems,
    page,
    loading,
    refreshing,
    error,
    notice,
    clientFallbackMode,
    richStatus,
    richContent,
    expanded: isExpanded,
    drillInto,
    jumpToBreadcrumb,
    goToPage,
    toggleTreeNode,
    setTreeNodePage,
    refresh,
  };
}
