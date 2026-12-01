import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { describe, expect, it, vi } from 'vitest';
import { VariablesPanel } from './VariablesPanel';
import { debugKernel } from '../test/debug-kernel';

const rowSummary = (rows: HTMLElement[]) =>
  rows.map(r => [
    r.querySelector('.variable-toggle')?.textContent ?? '',
    r.querySelector('.variable-name')?.textContent ?? '',
    r.querySelector('.variable-value')?.textContent ?? '',
    r.querySelector('.variable-badge')?.textContent ?? '',
  ]);

describe('VariablesPanel', () => {
  it('lists compact single-line rows, expands an object one level, and reads again after a run', async () => {
    let x = '1';
    const kernel = debugKernel({
      inspectVariables: () => ({
        variables: [
          { name: 'x', value: x, type: 'number', variablesReference: 0 },
          { name: 'moon', value: '{name, radius}', type: 'object', variablesReference: 5 },
        ],
      }),
      variables: (args: Record<string, unknown>) =>
        args.variablesReference === 5
          ? {
              variables: [
                { name: 'name', value: '"Io"', type: 'string', variablesReference: 0 },
                { name: 'orbit', value: '{…}', type: 'object', variablesReference: 6 },
              ],
            }
          : { variables: [{ name: 'days', value: '1.77', type: 'number' }] },
    });
    const { rerender } = render(
      <VariablesPanel kernel={kernel} status="idle" onClose={() => {}} />,
    );
    await waitFor(() =>
      expect(rowSummary(screen.getAllByRole('row'))).toEqual([
        ['▸', 'moon', '{name, radius}', '{…}'],
        ['', 'x', '1', ''],
      ]),
    );

    await userEvent.click(screen.getByRole('button', { name: 'Expand moon' }));
    await waitFor(() =>
      expect(rowSummary(screen.getAllByRole('row'))).toEqual([
        ['▾', 'moon', '{name, radius}', '{…}'],
        ['', 'name', '"Io"', ''],
        ['▸', 'orbit', '', '{…}'],
        ['', 'x', '1', ''],
      ]),
    );
    // One level at a time.
    expect(screen.queryByText('days')).not.toBeInTheDocument();

    // A run: busy, then idle. The list is read again, moon still open.
    x = '2';
    rerender(<VariablesPanel kernel={kernel} status="busy" onClose={() => {}} />);
    rerender(<VariablesPanel kernel={kernel} status="idle" onClose={() => {}} />);
    await waitFor(() => expect(screen.getByText('2')).toBeInTheDocument());
    expect(screen.getByText('"Io"')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Collapse moon' }));
    expect(screen.queryByText('"Io"')).not.toBeInTheDocument();
  });

  it('pages a large Map inline and supports Focus drill-in with breadcrumbs and page size', async () => {
    const total = 120;
    const kernel = debugKernel({
      debugInfo: { supportsVariablePaging: true },
      inspectVariables: {
        variables: [
          {
            name: 'flights',
            value: `Map(${total})`,
            type: 'Map',
            variablesReference: 11,
            indexedVariables: total,
            collectionKind: 'map',
          },
        ],
      },
      variables: (args: Record<string, unknown>) => {
        const start = Number(args.start ?? 0);
        const count = Number(args.count ?? 50);
        const end = Math.min(total, start + count);
        return {
          variables: Array.from({ length: Math.max(0, end - start) }, (_, i) => ({
            name: `"R${start + i}"`,
            value: String(start + i),
            type: 'number',
            variablesReference: 0,
            entryKind: 'map-entry',
          })),
          total,
        };
      },
    });

    render(<VariablesPanel kernel={kernel} status="idle" onClose={() => {}} />);
    await waitFor(() => expect(screen.getByText('Map(120)')).toBeInTheDocument());

    // Inline expand + inline pager navigation.
    await userEvent.click(screen.getByRole('button', { name: 'Expand flights' }));
    await waitFor(() => expect(screen.getByText('1–50 of 120')).toBeInTheDocument());
    expect(screen.getByText('"R0"')).toBeInTheDocument();
    expect(screen.getAllByText('→')).toHaveLength(50);

    await userEvent.click(screen.getByRole('button', { name: 'Next page of flights' }));
    await waitFor(() => expect(screen.getByText('51–100 of 120')).toBeInTheDocument());
    expect(screen.getByText('"R50"')).toBeInTheDocument();

    // Focus drill-in shows breadcrumb bar and pinned footer pager with page-size picker.
    await userEvent.click(screen.getByRole('button', { name: 'Focus flights' }));
    await waitFor(() =>
      expect(screen.getByRole('navigation', { name: 'Focused variable path' })).toBeInTheDocument(),
    );
    expect(screen.getByLabelText('Items per page for flights')).toHaveValue('50');

    await userEvent.selectOptions(screen.getByLabelText('Items per page for flights'), '25');
    await waitFor(() => expect(screen.getByText('1–25 of 120')).toBeInTheDocument());
    expect(screen.getByText('1/5')).toBeInTheDocument();

    // Clicking Globals returns to the root list.
    await userEvent.click(screen.getByRole('button', { name: 'Globals' }));
    await waitFor(() =>
      expect(
        screen.queryByRole('navigation', { name: 'Focused variable path' }),
      ).not.toBeInTheDocument(),
    );
  });

  it('copies a variable value via the row action button', async () => {
    const writeText = vi.fn(async () => {});
    Object.defineProperty(navigator, 'clipboard', {
      value: { writeText },
      configurable: true,
    });
    const kernel = debugKernel({
      inspectVariables: {
        variables: [{ name: 'greeting', value: '"hello"', type: 'string', variablesReference: 0 }],
      },
    });
    render(<VariablesPanel kernel={kernel} status="idle" onClose={() => {}} />);
    await waitFor(() => expect(screen.getByText('"hello"')).toBeInTheDocument());
    await userEvent.click(screen.getByRole('button', { name: 'Copy value of greeting' }));
    expect(writeText).toHaveBeenCalledWith('"hello"');
  });

  it('says when there is no kernel yet, or it can’t list variables', async () => {
    const { rerender } = render(<VariablesPanel onClose={() => {}} />);
    expect(screen.getByText('Run a cell to see its variables.')).toBeInTheDocument();
    rerender(
      <VariablesPanel
        kernel={debugKernel({}, { debugger: false })}
        status="idle"
        onClose={() => {}}
      />,
    );
    expect(await screen.findByText('This kernel can’t list variables.')).toBeInTheDocument();
  });

  it('says why the variables couldn’t be read', async () => {
    render(<VariablesPanel kernel={debugKernel({})} status="idle" onClose={() => {}} />);
    expect(await screen.findByRole('alert')).toHaveTextContent(
      'Couldn’t read the variables: no inspectVariables',
    );
  });

  it('waits for the kernel to be idle, and closes', async () => {
    const kernel = debugKernel({ inspectVariables: { variables: [] } });
    const onClose = vi.fn();
    render(<VariablesPanel kernel={kernel} status="busy" onClose={onClose} />);
    await act(() => new Promise(r => setTimeout(r, 300)));
    expect(kernel.requestDebug).not.toHaveBeenCalled();
    await userEvent.click(screen.getByTitle('Close Variables'));
    expect(onClose).toHaveBeenCalled();
  });
});
