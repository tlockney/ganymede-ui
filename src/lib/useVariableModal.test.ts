import { act, renderHook, waitFor } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { debugKernel } from '../test/debug-kernel';
import { useVariableModal } from './useVariableModal';
import { DATA_RESOURCE_MIME, type InspectorCapabilities, type Variable } from './variables';

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

const fullCaps: InspectorCapabilities = {
  paging: true,
  filter: true,
  sort: true,
  pureEvaluate: true,
};

const basicCaps: InspectorCapabilities = {
  paging: false,
  filter: false,
  sort: false,
  pureEvaluate: false,
};

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

describe('useVariableModal (#1105)', () => {
  it('isolates an eval-group ref on open, pages at 100 default, and supports 50/100/250 page sizes', async () => {
    const kernel = debugKernel({
      evaluate: () => ({
        result: 'Array(260)',
        type: 'Array',
        variablesReference: 700,
        indexedVariables: 260,
        collectionKind: 'array',
      }),
      variables: (args: Record<string, unknown>) => {
        const start = Number(args.start ?? 0);
        const count = Number(args.count ?? 100);
        return {
          variables: Array.from({ length: Math.min(count, Math.max(0, 260 - start)) }, (_, i) => ({
            name: String(start + i),
            value: String((start + i) * 2),
            type: 'number',
            variablesReference: 0,
            entryKind: 'index',
          })),
          total: 260,
        };
      },
    });

    const initial: Variable = {
      name: 'nums',
      value: 'Array(260)',
      type: 'Array',
      variablesReference: 10,
      indexedVariables: 260,
      collectionKind: 'array',
      evaluateName: 'nums',
    };

    const { result } = renderHook(() =>
      useVariableModal({
        kernel,
        capabilities: fullCaps,
        initialVariable: initial,
        rootPath: ['nums'],
      }),
    );

    await waitFor(() => expect(result.current.items).toHaveLength(100));
    expect(result.current.view).toBe('table');
    expect(result.current.pageSize).toBe(100);
    expect(result.current.active.variablesReference).toBe(700);
    expect(result.current.page).toMatchObject({
      start: 0,
      pageSize: 100,
      count: 100,
      total: 260,
      hasMore: true,
      totalKnown: true,
    });

    // Uses the isolated eval ref (700), not the sidebar ref (10).
    expect(kernel.requestDebug).toHaveBeenCalledWith(
      expect.objectContaining({
        command: 'variables',
        arguments: { variablesReference: 700, start: 0, count: 100 },
      }),
    );

    // Go to page 2 (start 100), then change page size to 250 (resets to start 0).
    act(() => result.current.goToPage(100));
    await waitFor(() => expect(result.current.page?.start).toBe(100));
    expect(result.current.items[0]?.name).toBe('100');

    act(() => result.current.goToPage(100, 250));
    await waitFor(() => expect(result.current.items).toHaveLength(250));
    expect(result.current.pageSize).toBe(250);
    expect(result.current.page?.start).toBe(0);
    expect(result.current.page?.hasMore).toBe(true);

    // Clamp past-end start requests cleanly.
    act(() => result.current.goToPage(500));
    await waitFor(() => expect(result.current.page?.start).toBe(250));
    expect(result.current.items).toHaveLength(10);
    expect(result.current.page?.hasMore).toBe(false);
  });

  it('debounces server-side filter, cycles column sorts, and falls back to client filter/sort on legacy kernels', async () => {
    const serverKernel = debugKernel({
      evaluate: () => ({
        result: 'Map(3)',
        type: 'Map',
        variablesReference: 50,
        indexedVariables: 3,
        collectionKind: 'map',
      }),
      variables: (args: Record<string, unknown>) => {
        const q = String(args.query ?? '');
        const rows = [
          { name: 'b', value: '20', type: 'number', variablesReference: 0 },
          { name: 'a', value: '10', type: 'number', variablesReference: 0 },
          { name: 'c', value: '30', type: 'number', variablesReference: 0 },
        ].filter(r => !q || r.name.includes(q));
        return { variables: rows, total: 3, totalMatched: rows.length };
      },
    });
    const mapVar: Variable = {
      name: 'scores',
      value: 'Map(3)',
      type: 'Map',
      variablesReference: 5,
      indexedVariables: 3,
      collectionKind: 'map',
      evaluateName: 'scores',
    };

    const { result, unmount } = renderHook(() =>
      useVariableModal({
        kernel: serverKernel,
        capabilities: fullCaps,
        initialVariable: mapVar,
        rootPath: ['scores'],
      }),
    );

    await waitFor(() => expect(result.current.items).toHaveLength(3));
    expect(result.current.clientFallbackMode).toBeNull();

    // Debounced server filter.
    act(() => result.current.setFilter('b'));
    await waitFor(() => expect(result.current.items).toHaveLength(1));
    expect(serverKernel.requestDebug).toHaveBeenLastCalledWith(
      expect.objectContaining({
        command: 'variables',
        arguments: expect.objectContaining({ variablesReference: 50, query: 'b' }),
      }),
    );

    // Cycle key sort: natural -> key:asc -> key:desc -> natural.
    act(() => result.current.cycleColumnSort('key'));
    await waitFor(() => expect(result.current.sortBy).toBe('key'));
    expect(result.current.sortDir).toBe('asc');

    act(() => result.current.cycleColumnSort('key'));
    await waitFor(() => expect(result.current.sortDir).toBe('desc'));

    act(() => result.current.cycleColumnSort('key'));
    await waitFor(() => expect(result.current.sortBy).toBe('natural'));
    unmount();

    // Client fallback mode on a multi-page collection when kernel lacks filter/sort.
    const legacyKernel = debugKernel({
      variables: () => ({
        variables: [
          { name: 'zeta', value: '20', type: 'number', variablesReference: 0 },
          { name: 'alpha', value: '5', type: 'number', variablesReference: 0 },
        ],
        total: 200,
      }),
    });
    const legacyVar: Variable = {
      name: 'legacy',
      value: 'dict(200)',
      type: 'dict',
      variablesReference: 11,
      namedVariables: 200,
    };
    const legacy = renderHook(() =>
      useVariableModal({
        kernel: legacyKernel,
        capabilities: basicCaps,
        initialVariable: legacyVar,
        rootPath: ['legacy'],
      }),
    );
    await waitFor(() => expect(legacy.result.current.items).toHaveLength(2));
    expect(legacy.result.current.clientFallbackMode).toBeNull();

    act(() => legacy.result.current.setSort('value', 'asc'));
    expect(legacy.result.current.clientFallbackMode).toBe('sort');
    expect(legacy.result.current.items.map(i => i.name)).toEqual(['alpha', 'zeta']);

    act(() => legacy.result.current.setFilter('alp'));
    expect(legacy.result.current.clientFallbackMode).toBe('both');
    expect(legacy.result.current.items.map(i => i.name)).toEqual(['alpha']);
  });

  it('drills into nested containers, jumps breadcrumbs, expands tree branches, and pages inline children', async () => {
    const kernel = debugKernel({
      variables: (args: Record<string, unknown>) => {
        const ref = Number(args.variablesReference);
        const start = Number(args.start ?? 0);
        const count = Number(args.count ?? 100);
        if (ref === 1) {
          return {
            variables: [
              {
                name: 'nested',
                value: 'Object',
                type: 'Object',
                variablesReference: 2,
                namedVariables: 120,
                collectionKind: 'object',
                evaluateName: 'root.nested',
              },
            ],
            total: 1,
          };
        }
        return {
          variables: Array.from({ length: Math.min(count, Math.max(0, 120 - start)) }, (_, i) => ({
            name: `k${start + i}`,
            value: String(start + i),
            type: 'number',
            variablesReference: 0,
          })),
          total: 120,
        };
      },
    });

    const rootVar: Variable = {
      name: 'root',
      value: 'Object',
      type: 'Object',
      variablesReference: 1,
      namedVariables: 1,
      collectionKind: 'object',
      evaluateName: 'root',
    };
    const { result } = renderHook(() =>
      useVariableModal({
        kernel,
        capabilities: { paging: true, filter: true, sort: true, pureEvaluate: false },
        initialVariable: rootVar,
        rootPath: ['root'],
      }),
    );

    await waitFor(() => expect(result.current.items).toHaveLength(1));
    expect(result.current.view).toBe('tree');

    // Expand nested child inline in Tree view, then page its children.
    const nestedNode = result.current.items[0]!;
    await act(() => result.current.toggleTreeNode(nestedNode));
    await waitFor(() => expect(result.current.items[0]?.children).toHaveLength(100));
    expect(result.current.expanded(result.current.items[0]!)).toBe(true);

    await act(() => result.current.setTreeNodePage(result.current.items[0]!, 100));
    await waitFor(() => expect(result.current.items[0]?.children).toHaveLength(20));
    expect(result.current.items[0]?.children?.[0]?.name).toBe('k100');

    // Collapse keeps loaded children cached.
    await act(() => result.current.toggleTreeNode(result.current.items[0]!));
    expect(result.current.expanded(result.current.items[0]!)).toBe(false);

    // Drill into nested node, then jump back to root breadcrumb.
    act(() => result.current.drillInto(nestedNode));
    await waitFor(() => expect(result.current.trail.map(t => t.name)).toEqual(['root', 'nested']));
    await waitFor(() => expect(result.current.items).toHaveLength(100));
    expect(result.current.items[0]?.name).toBe('k0');

    act(() => result.current.jumpToBreadcrumb(0));
    await waitFor(() => expect(result.current.trail.map(t => t.name)).toEqual(['root']));
    await waitFor(() => expect(result.current.items[0]?.name).toBe('nested'));
  });

  it('self-heals evicted references during loadPage when pureEvaluate is available', async () => {
    let evaluateCount = 0;
    const kernel = debugKernel({
      evaluate: () => {
        evaluateCount++;
        return {
          result: 'Array(150)',
          type: 'Array',
          variablesReference: evaluateCount === 1 ? 100 : 200,
          indexedVariables: 150,
          collectionKind: 'array',
        };
      },
      variables: (args: Record<string, unknown>) => {
        if (args.variablesReference === 100 && args.start === 0) {
          return {
            variables: [{ name: '0', value: '1', type: 'number', variablesReference: 0 }],
            total: 150,
          };
        }
        if (args.variablesReference === 100) {
          throw new Error('Unknown variablesReference 100');
        }
        return {
          variables: [{ name: '100', value: '2', type: 'number', variablesReference: 0 }],
          total: 150,
        };
      },
    });

    const arr: Variable = {
      name: 'arr',
      value: 'Array(150)',
      type: 'Array',
      variablesReference: 10,
      indexedVariables: 150,
      collectionKind: 'array',
      evaluateName: 'arr',
    };
    const { result } = renderHook(() =>
      useVariableModal({ kernel, capabilities: fullCaps, initialVariable: arr, rootPath: ['arr'] }),
    );
    await waitFor(() => expect(result.current.items[0]?.name).toBe('0'));

    // Next page triggers eviction on ref 100 -> re-evaluates to ref 200 -> succeeds.
    act(() => result.current.goToPage(100));
    await waitFor(() => expect(result.current.items[0]?.name).toBe('100'));
    expect(result.current.active.variablesReference).toBe(200);
    expect(result.current.error).toBeNull();
  });

  it('drops stale out-of-order page and rich responses when navigating quickly', async () => {
    const firstPage = deferred<Record<string, unknown>>();
    const secondPage = deferred<Record<string, unknown>>();
    const firstRich = deferred<Record<string, unknown>>();
    const kernel = debugKernel({
      variables: (args: Record<string, unknown>) => {
        if (args.variablesReference === 1) return firstPage.promise;
        return secondPage.promise;
      },
      richInspectVariables: () => firstRich.promise,
    });

    const root: Variable = {
      name: 'root',
      value: 'Object',
      type: 'Object',
      variablesReference: 1,
      evaluateName: 'root',
    };
    const child: Variable = {
      name: 'child',
      value: 'Object',
      type: 'Object',
      variablesReference: 2,
      evaluateName: 'root.child',
    };

    const { result } = renderHook(() =>
      useVariableModal({
        kernel,
        capabilities: { paging: true, filter: false, sort: false, pureEvaluate: false },
        initialVariable: root,
        rootPath: ['root'],
      }),
    );

    // Switch to Raw to kick off richInspectVariables on root, then drill into child before either settles.
    act(() => result.current.setView('raw'));
    act(() => result.current.drillInto(child));

    // Resolve child's page first, then resolve stale root page and stale root rich bundle.
    await act(async () => {
      secondPage.resolve({
        variables: [{ name: 'fresh', value: '42', type: 'number', variablesReference: 0 }],
        total: 1,
      });
      await Promise.resolve();
    });
    await waitFor(() => expect(result.current.items[0]?.name).toBe('fresh'));

    await act(async () => {
      firstPage.resolve({
        variables: [{ name: 'stale', value: '0', type: 'number', variablesReference: 0 }],
        total: 1,
      });
      firstRich.resolve({ data: { 'text/plain': 'STALE RICH' } });
      await Promise.resolve();
    });
    expect(result.current.items.map(i => i.name)).toEqual(['fresh']);
    expect(result.current.richContent.text).not.toBe('STALE RICH');
  });

  it('refreshes via pureEvaluate or non-pureEvaluate path walk and surfaces notices when variables vanish', async () => {
    // 1. pureEvaluate refresh: updates value, then notices when variable is undefined.
    let evalMode: 'updated' | 'sideEffect' | 'missing' = 'updated';
    const evalKernel = debugKernel({
      evaluate: () => {
        if (evalMode === 'updated') {
          return { result: '"v2"', type: 'string', variablesReference: 0 };
        }
        if (evalMode === 'sideEffect') {
          throw new Error('Possible side-effect in debug-evaluation');
        }
        throw new Error('ReferenceError: x is not defined');
      },
      richInspectVariables: () => ({ data: { 'text/plain': 'v2' } }),
    });
    const prim: Variable = {
      name: 'x',
      value: '"v1"',
      type: 'string',
      variablesReference: 0,
      evaluateName: 'x',
    };
    const evalHook = renderHook(() =>
      useVariableModal({
        kernel: evalKernel,
        capabilities: fullCaps,
        initialVariable: prim,
        rootPath: ['\u0001eval'],
      }),
    );
    await waitFor(() => expect(evalHook.result.current.richStatus).toBe('ready'));

    await act(() => evalHook.result.current.refresh());
    expect(evalHook.result.current.active.value).toBe('"v2"');
    expect(evalHook.result.current.notice).toBeNull();

    evalMode = 'sideEffect';
    await act(() => evalHook.result.current.refresh());
    expect(evalHook.result.current.error).toMatch(/read-only/i);
    expect(evalHook.result.current.notice).toBeNull();

    evalMode = 'missing';
    await act(() => evalHook.result.current.refresh());
    expect(evalHook.result.current.notice).toBe('x is no longer defined in this kernel.');
    evalHook.unmount();

    // 2. Non-pureEvaluate refresh walks inspectVariables + drilled trail, and notices when a drilled child vanishes.
    let childPresent = true;
    const walkKernel = debugKernel({
      inspectVariables: () => ({
        variables: [
          {
            name: 'bag',
            value: 'dict(1)',
            type: 'dict',
            variablesReference: 30,
            namedVariables: 1,
          },
        ],
      }),
      variables: (args: Record<string, unknown>) => {
        if (args.variablesReference === 30) {
          return {
            variables: childPresent
              ? [{ name: 'inner', value: 'dict(1)', type: 'dict', variablesReference: 31 }]
              : [],
            total: childPresent ? 1 : 0,
          };
        }
        return {
          variables: [{ name: 'leaf', value: '99', type: 'int', variablesReference: 0 }],
          total: 1,
        };
      },
      richInspectVariables: () => ({
        data: {
          [DATA_RESOURCE_MIME]: { schema: { fields: [{ name: 'leaf' }] }, data: [{ leaf: 99 }] },
        },
      }),
    });
    const bag: Variable = { name: 'bag', value: 'dict(1)', type: 'dict', variablesReference: 30 };
    const walkHook = renderHook(() =>
      useVariableModal({
        kernel: walkKernel,
        capabilities: basicCaps,
        initialVariable: bag,
        rootPath: ['bag'],
      }),
    );
    await waitFor(() => expect(walkHook.result.current.items[0]?.name).toBe('inner'));
    act(() => walkHook.result.current.drillInto(walkHook.result.current.items[0]!));
    await waitFor(() => expect(walkHook.result.current.items[0]?.name).toBe('leaf'));

    // Refresh while child still exists succeeds.
    await act(() => walkHook.result.current.refresh());
    await waitFor(() => expect(walkHook.result.current.items[0]?.name).toBe('leaf'));
    expect(walkHook.result.current.notice).toBeNull();

    // Refresh after drilled child vanishes shows notice.
    childPresent = false;
    await act(() => walkHook.result.current.refresh());
    expect(walkHook.result.current.notice).toBe('inner is no longer defined in this kernel.');
  });
});
