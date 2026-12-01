import { useCallback, useEffect, useRef, useState } from 'react';
import {
  DEFAULT_PAGE_SIZE,
  NO_INSPECTOR_CAPABILITIES,
  type DebugKernel,
  type InspectorCapabilities,
  type Variable,
  canListVariables,
  childVariablesPage,
  inspectVariables,
  inspectorCapabilities,
  variableTotal,
} from './variables';
import { messageOf } from './problems';

/** Pagination window for an expanded or focused container. */
export type VariablePageInfo = {
  start: number;
  count: number;
  total: number;
  pageSize: number;
  truncated?: boolean;
};

/** A row of the tree: a variable, where it is (its names from the top), and its current page of members once asked for. */
export type VariableNode = Variable & {
  path: string[];
  children?: VariableNode[];
  page?: VariablePageInfo;
  loading?: boolean;
};

export type VariablesState =
  | { kind: 'no-kernel' }
  | { kind: 'unsupported' }
  | { kind: 'loading' }
  | { kind: 'error'; message: string }
  | {
      kind: 'ready';
      variables: VariableNode[];
      capabilities: InspectorCapabilities;
      focusPath: string[];
    };

const key = (path: string[]) => path.join('\u0000');

/** Cached capabilities per kernel connection so refreshes don't repeat `debugInfo`. */
const capabilityCache = new WeakMap<DebugKernel, InspectorCapabilities>();

async function capabilitiesOf(kernel: DebugKernel): Promise<InspectorCapabilities> {
  const cached = capabilityCache.get(kernel);
  if (cached) return cached;
  const caps = await inspectorCapabilities(kernel);
  capabilityCache.set(kernel, caps);
  return caps;
}

/**
 * Reads one page `[start, start + pageSize)` of `node`'s children.
 * If a kernel ignores `count` and returns the full collection, slices client-side
 * so the UI and native bridge stay bounded to `pageSize` rows.
 */
async function fetchNodePage(
  kernel: DebugKernel,
  node: VariableNode,
  start: number,
  pageSize: number,
): Promise<{ children: VariableNode[]; page: VariablePageInfo }> {
  const safeStart = Math.max(0, Math.floor(start));
  const safeSize = Math.max(1, Math.floor(pageSize));
  const reply = await childVariablesPage(kernel, node.variablesReference, {
    start: safeStart,
    count: safeSize,
  });

  // Older kernels or non-paging adapters may ignore `start`/`count` and return
  // the entire collection at once.
  const kernelIgnoredCount = reply.variables.length > safeSize;
  const fallbackTotal = variableTotal(node);
  const total = kernelIgnoredCount
    ? (reply.totalMatched ?? reply.total ?? reply.variables.length)
    : (reply.totalMatched ??
      reply.total ??
      (reply.variables.length > 0
        ? Math.max(safeStart + reply.variables.length, fallbackTotal ?? 0)
        : (fallbackTotal ?? 0)));

  // If the collection shrank past the remembered offset on refresh, clamp to the last valid page.
  if (total > 0 && safeStart >= total) {
    const clampedStart = Math.floor((total - 1) / safeSize) * safeSize;
    if (kernelIgnoredCount) {
      const slice = reply.variables.slice(clampedStart, clampedStart + safeSize);
      return {
        children: slice.map(c => ({ ...c, path: [...node.path, c.name] })),
        page: {
          start: clampedStart,
          count: slice.length,
          total,
          pageSize: safeSize,
          ...(reply.truncated ? { truncated: true } : {}),
        },
      };
    }
    if (clampedStart !== safeStart) {
      return fetchNodePage(kernel, node, clampedStart, safeSize);
    }
  }

  const slice = kernelIgnoredCount
    ? reply.variables.slice(safeStart, safeStart + safeSize)
    : reply.variables;

  return {
    children: slice.map(c => ({ ...c, path: [...node.path, c.name] })),
    page: {
      start: safeStart,
      count: slice.length,
      total,
      pageSize: safeSize,
      ...(reply.truncated ? { truncated: true } : {}),
    },
  };
}

/**
 * The kernel's variables while `active`, read again each time the kernel
 * goes idle (after a run). Objects expand one level at a time, paged
 * (default 50 items) and optionally focused via breadcrumbs; what was
 * expanded stays expanded after a refresh, read again by name.
 */
export function useVariables(
  kernel: DebugKernel | undefined,
  status: string | undefined,
  active: boolean,
) {
  const [state, setState] = useState<VariablesState>({ kind: 'no-kernel' });
  const [expanded, setExpanded] = useState<Set<string>>(new Set());
  const expandedRef = useRef(expanded);
  expandedRef.current = expanded;
  const focusPathRef = useRef<string[]>([]);
  const pagesRef = useRef<Map<string, { start: number; pageSize: number }>>(new Map());
  const nodeSeqRef = useRef<Map<string, number>>(new Map());
  const lastKernelRef = useRef<DebugKernel | undefined>(kernel);
  // Results for an older kernel or refresh are dropped.
  const generation = useRef(0);

  // Reset per-kernel UI state when switching notebooks or after a kernel restart.
  useEffect(() => {
    if (lastKernelRef.current !== kernel) {
      lastKernelRef.current = kernel;
      expandedRef.current = new Set();
      setExpanded(new Set());
      focusPathRef.current = [];
      pagesRef.current.clear();
      nodeSeqRef.current.clear();
    }
  }, [kernel]);

  const load = useCallback(async () => {
    const mine = ++generation.current;
    if (!kernel) return setState({ kind: 'no-kernel' });
    // Rows already shown stay until the new ones come.
    setState(s => (s.kind === 'ready' ? s : { kind: 'loading' }));
    try {
      if (!(await canListVariables(kernel))) {
        if (mine === generation.current) setState({ kind: 'unsupported' });
        return;
      }
      const [top, capabilities] = await Promise.all([
        inspectVariables(kernel),
        capabilitiesOf(kernel),
      ]);
      if (mine !== generation.current) return;
      const nodes: VariableNode[] = top.map(v => ({ ...v, path: [v.name] }));

      // Re-resolve any focused path first so its ancestor chain stays loaded
      // across refreshes; fall back to Globals if the target vanished.
      let activeFocus = focusPathRef.current;
      const focusPrefixes = new Set<string>();
      for (let i = 1; i <= activeFocus.length; i++) {
        focusPrefixes.add(key(activeFocus.slice(0, i)));
      }

      const loadedPaths = new Set<string>();
      const fill = async (list: VariableNode[]) => {
        for (const node of list) {
          const pk = key(node.path);
          const wantsChildren = expandedRef.current.has(pk) || focusPrefixes.has(pk);
          if (!node.variablesReference || !wantsChildren || loadedPaths.has(pk)) continue;
          loadedPaths.add(pk);
          const stored = pagesRef.current.get(pk);
          const { children, page } = await fetchNodePage(
            kernel,
            node,
            stored?.start ?? 0,
            stored?.pageSize ?? DEFAULT_PAGE_SIZE,
          );
          if (mine !== generation.current) return;
          pagesRef.current.set(pk, { start: page.start, pageSize: page.pageSize });
          node.children = children;
          node.page = page;
          await fill(node.children);
        }
      };
      await fill(nodes);
      if (mine !== generation.current) return;

      if (activeFocus.length > 0 && !nodeAt(nodes, activeFocus)?.variablesReference) {
        activeFocus = [];
        focusPathRef.current = [];
      }

      setState({
        kind: 'ready',
        variables: nodes,
        capabilities,
        focusPath: activeFocus,
      });
    } catch (e) {
      if (mine === generation.current) setState({ kind: 'error', message: messageOf(e) });
    }
  }, [kernel]);

  // On showing, on a new kernel, and when a run ends (the kernel goes idle).
  useEffect(() => {
    if (!active) {
      // Nothing is read while hidden, so the kernel may change unseen:
      // shown again, it says it is reading rather than keep old rows.
      generation.current++;
      setState(s => (s.kind === 'loading' ? s : { kind: 'loading' }));
      return;
    }
    if (!kernel) {
      generation.current++;
      setState({ kind: 'no-kernel' });
      return;
    }
    if (status && status !== 'idle') return;
    const timer = setTimeout(() => void load(), 150);
    return () => clearTimeout(timer);
  }, [active, kernel, status, load]);

  const loadNodePage = useCallback(
    async (node: VariableNode, start: number, pageSize: number) => {
      if (!kernel || !node.variablesReference) return;
      const pk = key(node.path);
      const mine = generation.current;
      const seq = (nodeSeqRef.current.get(pk) ?? 0) + 1;
      nodeSeqRef.current.set(pk, seq);
      setState(s =>
        s.kind === 'ready'
          ? { ...s, variables: withNode(s.variables, node.path, n => ({ ...n, loading: true })) }
          : s,
      );
      try {
        const { children, page } = await fetchNodePage(kernel, node, start, pageSize);
        if (mine !== generation.current || nodeSeqRef.current.get(pk) !== seq) return;
        pagesRef.current.set(pk, { start: page.start, pageSize: page.pageSize });
        setState(s =>
          s.kind === 'ready'
            ? {
                ...s,
                variables: withNode(s.variables, node.path, n => ({
                  ...n,
                  children,
                  page,
                  loading: false,
                })),
              }
            : s,
        );
      } catch (e) {
        if (mine !== generation.current || nodeSeqRef.current.get(pk) !== seq) return;
        setState({ kind: 'error', message: messageOf(e) });
      }
    },
    [kernel],
  );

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
      focusPathRef.current = path;
      setState(s => (s.kind === 'ready' ? { ...s, focusPath: path } : s));
      if (!path.length || !node || !node.variablesReference || node.children) return;
      const pk = key(node.path);
      const stored = pagesRef.current.get(pk);
      await loadNodePage(node, stored?.start ?? 0, stored?.pageSize ?? DEFAULT_PAGE_SIZE);
    },
    [loadNodePage],
  );

  const isExpanded = useCallback((node: VariableNode) => expanded.has(key(node.path)), [expanded]);

  return {
    state,
    expanded: isExpanded,
    toggle,
    setPage,
    focus,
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
