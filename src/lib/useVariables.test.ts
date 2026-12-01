import { act, renderHook, waitFor } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { debugKernel } from '../test/debug-kernel';
import type { DebugKernel } from './variables';
import { useVariables } from './useVariables';

const kernelWith = (name: string) =>
  debugKernel({
    inspectVariables: { variables: [{ name, value: '1', type: 'number', variablesReference: 0 }] },
  });

describe('useVariables', () => {
  it('doesn’t show the old kernel’s rows when shown again after a kernel change', async () => {
    const first = kernelWith('a');
    const { result, rerender } = renderHook(
      ({ kernel, active }) => useVariables(kernel, 'idle', active),
      { initialProps: { kernel: first, active: true } },
    );
    await waitFor(() =>
      expect(result.current.state).toMatchObject({ kind: 'ready', variables: [{ name: 'a' }] }),
    );
    // Hidden, then another notebook's kernel.
    rerender({ kernel: first, active: false });
    const second = kernelWith('b');
    rerender({ kernel: second, active: false });
    expect(second.requestDebug).not.toHaveBeenCalled();
    act(() => rerender({ kernel: second, active: true }));
    expect(result.current.state).toEqual({ kind: 'loading' });
    await waitFor(() =>
      expect(result.current.state).toMatchObject({ kind: 'ready', variables: [{ name: 'b' }] }),
    );
  });

  it('pages through a large collection and clamps when it shrinks after a run', async () => {
    let total = 120;
    const kernel = debugKernel({
      debugInfo: { supportsVariablePaging: true },
      inspectVariables: () => ({
        variables: [
          {
            name: 'flights',
            value: `Map(${total})`,
            type: 'Map',
            variablesReference: 10,
            indexedVariables: total,
            collectionKind: 'map',
          },
        ],
      }),
      variables: (args: Record<string, unknown>) => {
        const start = Number(args.start ?? 0);
        const count = Number(args.count ?? 50);
        const end = Math.min(total, start + count);
        return {
          variables: Array.from({ length: Math.max(0, end - start) }, (_, i) => ({
            name: `"K${start + i}"`,
            value: String(start + i),
            type: 'number',
            variablesReference: 0,
            entryKind: 'map-entry',
          })),
          total,
        };
      },
    });

    const { result, rerender } = renderHook(({ status }) => useVariables(kernel, status, true), {
      initialProps: { status: 'idle' },
    });

    await waitFor(() => expect(result.current.state.kind).toBe('ready'));
    const root = () => {
      if (result.current.state.kind !== 'ready') throw new Error('expected ready');
      return result.current.state.variables[0]!;
    };

    await act(async () => {
      await result.current.toggle(root());
    });
    expect(root().children).toHaveLength(50);
    expect(root().children?.[0]?.name).toBe('"K0"');
    expect(root().page).toEqual({ start: 0, count: 50, total: 120, pageSize: 50 });

    // Page 3 (start = 100): 20 remaining entries.
    await act(async () => {
      await result.current.setPage(root(), 100);
    });
    expect(root().children).toHaveLength(20);
    expect(root().children?.[0]?.name).toBe('"K100"');
    expect(root().page).toEqual({ start: 100, count: 20, total: 120, pageSize: 50 });

    // Shrink the collection to 30 entries and trigger a cell run: offset clamps back to 0.
    total = 30;
    rerender({ status: 'busy' });
    rerender({ status: 'idle' });
    await waitFor(() => expect(root().children).toHaveLength(30));
    expect(root().children?.[0]?.name).toBe('"K0"');
    expect(root().page).toEqual({ start: 0, count: 30, total: 30, pageSize: 50 });
  });

  it('falls back to client-side slicing when an older kernel ignores count', async () => {
    const all = Array.from({ length: 80 }, (_, i) => ({
      name: String(i),
      value: String(i * 2),
      type: 'number',
      variablesReference: 0,
    }));
    const kernel = debugKernel({
      inspectVariables: {
        variables: [{ name: 'nums', value: '[…]', type: 'list', variablesReference: 7 }],
      },
      // Ignores start/count and returns all 80 entries every time (like older ipykernel).
      variables: { variables: all },
    });

    const { result } = renderHook(() => useVariables(kernel, 'idle', true));
    await waitFor(() => expect(result.current.state.kind).toBe('ready'));
    const nums = () => {
      if (result.current.state.kind !== 'ready') throw new Error('expected ready');
      return result.current.state.variables[0]!;
    };

    await act(async () => {
      await result.current.toggle(nums());
    });
    expect(nums().children).toHaveLength(50);
    expect(nums().children?.[0]?.name).toBe('0');
    expect(nums().page).toEqual({ start: 0, count: 50, total: 80, pageSize: 50 });

    await act(async () => {
      await result.current.setPage(nums(), 50);
    });
    expect(nums().children).toHaveLength(30);
    expect(nums().children?.[0]?.name).toBe('50');
    expect(nums().page).toEqual({ start: 50, count: 30, total: 80, pageSize: 50 });
  });

  it('drops out-of-order page replies for the same container', async () => {
    let resolveFirst!: (v: unknown) => void;
    let resolveSecond!: (v: unknown) => void;
    let calls = 0;

    const requestDebug = vi.fn(
      (content: { command: string; arguments?: Record<string, unknown> }) => {
        if (content.command === 'debugInfo') {
          return {
            done: Promise.resolve({
              content: { success: true, body: { supportsVariablePaging: true } },
            }),
          };
        }
        if (content.command === 'inspectVariables') {
          return {
            done: Promise.resolve({
              content: {
                success: true,
                body: {
                  variables: [
                    {
                      name: 'big',
                      value: 'Array(200)',
                      type: 'Array',
                      variablesReference: 9,
                      indexedVariables: 200,
                    },
                  ],
                },
              },
            }),
          };
        }
        calls++;
        if (calls === 1) {
          return {
            done: Promise.resolve({
              content: {
                success: true,
                body: {
                  variables: [{ name: '0', value: '"p0"', type: 'string', variablesReference: 0 }],
                  total: 200,
                },
              },
            }),
          };
        }
        return {
          done: new Promise(resolve => {
            if (calls === 2) resolveFirst = resolve;
            else resolveSecond = resolve;
          }),
        };
      },
    );
    const kernel = {
      requestDebug,
      info: Promise.resolve({ debugger: true }),
    } as unknown as DebugKernel;

    const { result } = renderHook(() => useVariables(kernel, 'idle', true));
    await waitFor(() => expect(result.current.state.kind).toBe('ready'));
    const big = () => {
      if (result.current.state.kind !== 'ready') throw new Error('expected ready');
      return result.current.state.variables[0]!;
    };

    await act(async () => {
      await result.current.toggle(big());
    });

    let p1!: Promise<void>;
    let p2!: Promise<void>;
    act(() => {
      p1 = result.current.setPage(big(), 50);
      p2 = result.current.setPage(big(), 100);
    });

    // Second request resolves first, then stale first request resolves later.
    resolveSecond({
      content: {
        success: true,
        body: {
          variables: [{ name: '100', value: '"p2"', type: 'string', variablesReference: 0 }],
          total: 200,
        },
      },
    });
    await act(async () => {
      await p2;
    });
    expect(big().children?.[0]?.name).toBe('100');

    resolveFirst({
      content: {
        success: true,
        body: {
          variables: [{ name: '50', value: '"p1"', type: 'string', variablesReference: 0 }],
          total: 200,
        },
      },
    });
    await act(async () => {
      await p1;
    });
    // Must stay on page 2 (start 100), not revert to stale page 1 (start 50).
    expect(big().children?.[0]?.name).toBe('100');
  });

  it('supports Focus drill-in and returns to Globals if the focused variable vanishes', async () => {
    let present = true;
    const kernel = debugKernel({
      inspectVariables: () => ({
        variables: present
          ? [{ name: 'nested', value: '{…}', type: 'object', variablesReference: 5 }]
          : [{ name: 'other', value: '1', type: 'number', variablesReference: 0 }],
      }),
      variables: {
        variables: [{ name: 'inner', value: '"ok"', type: 'string', variablesReference: 0 }],
      },
    });

    const { result, rerender } = renderHook(({ status }) => useVariables(kernel, status, true), {
      initialProps: { status: 'idle' },
    });
    await waitFor(() => expect(result.current.state.kind).toBe('ready'));
    const first =
      result.current.state.kind === 'ready' ? result.current.state.variables[0]! : undefined;

    await act(async () => {
      await result.current.focus(['nested'], first);
    });
    expect(result.current.state).toMatchObject({
      kind: 'ready',
      focusPath: ['nested'],
    });

    // After a run where `nested` still exists, focus stays on `nested`.
    rerender({ status: 'busy' });
    rerender({ status: 'idle' });
    await waitFor(() =>
      expect(result.current.state).toMatchObject({ kind: 'ready', focusPath: ['nested'] }),
    );

    // After a run where `nested` vanishes, focus resets to Globals ([]).
    present = false;
    rerender({ status: 'busy' });
    rerender({ status: 'idle' });
    await waitFor(() =>
      expect(result.current.state).toMatchObject({
        kind: 'ready',
        focusPath: [],
        variables: [{ name: 'other' }],
      }),
    );
  });
});
