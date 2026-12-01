import '../test/notebook-env';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { DATA_RESOURCE_MIME, type InspectorCapabilities, type Variable } from '../lib/variables';
import { debugKernel } from '../test/debug-kernel';
import { VariableModal } from './VariableModal';

afterEach(() => {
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

describe('VariableModal (#1105)', () => {
  it('opens a dialog with Escape close, sortable table headers, drill-in breadcrumbs, paging, and page size control', async () => {
    const onClose = vi.fn();
    const kernel = debugKernel({
      evaluate: (args: Record<string, unknown>) => {
        if (args.expression === 'records') {
          return {
            result: 'Array(130)',
            type: 'Array',
            variablesReference: 40,
            indexedVariables: 130,
            collectionKind: 'array',
          };
        }
        return {
          result: 'Object',
          type: 'Object',
          variablesReference: 41,
          namedVariables: 1,
          collectionKind: 'object',
        };
      },
      variables: (args: Record<string, unknown>) => {
        if (args.variablesReference === 41) {
          return {
            variables: [
              { name: 'city', value: '"Seattle"', type: 'string', variablesReference: 0 },
            ],
            total: 1,
          };
        }
        const start = Number(args.start ?? 0);
        const count = Number(args.count ?? 100);
        return {
          variables: Array.from({ length: Math.min(count, Math.max(0, 130 - start)) }, (_, i) => ({
            name: String(start + i),
            value: i === 0 && start === 0 ? '{city: "Seattle"}' : String(start + i),
            type: i === 0 && start === 0 ? 'Object' : 'number',
            variablesReference: i === 0 && start === 0 ? 41 : 0,
            namedVariables: i === 0 && start === 0 ? 1 : undefined,
            collectionKind: i === 0 && start === 0 ? 'object' : 'primitive',
            entryKind: 'index',
            evaluateName: `records[${start + i}]`,
          })),
          total: 130,
        };
      },
    });

    const records: Variable = {
      name: 'records',
      value: 'Array(130)',
      type: 'Array',
      variablesReference: 4,
      indexedVariables: 130,
      collectionKind: 'array',
      evaluateName: 'records',
    };

    render(
      <VariableModal
        kernel={kernel}
        capabilities={fullCaps}
        variable={records}
        rootPath={['records']}
        trusted={true}
        onClose={onClose}
      />,
    );

    const dialog = screen.getByRole('dialog', { name: 'records' });
    expect(dialog).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Close' })).toHaveFocus();

    // Defaults to Table view with 100 items and Index/Type/Value headers.
    await waitFor(() => expect(screen.getByText('1–100 of 130')).toBeInTheDocument());
    expect(screen.getByRole('button', { name: 'Table' })).toHaveAttribute('aria-pressed', 'true');
    const indexHeader = screen.getByRole('columnheader', { name: /Index/ });
    expect(indexHeader).toHaveAttribute('aria-sort', 'none');

    // Clicking column header cycles sort ascending -> descending -> natural.
    await userEvent.click(within(indexHeader).getByRole('button'));
    await waitFor(() => expect(indexHeader).toHaveAttribute('aria-sort', 'ascending'));
    await userEvent.click(within(indexHeader).getByRole('button'));
    await waitFor(() => expect(indexHeader).toHaveAttribute('aria-sort', 'descending'));

    // Page forward with Next and switch page size to 50.
    await userEvent.click(screen.getByRole('button', { name: 'Next page of records' }));
    await waitFor(() => expect(screen.getByText('101–130 of 130')).toBeInTheDocument());
    await userEvent.selectOptions(screen.getByRole('combobox', { name: 'Modal page size' }), '50');
    await waitFor(() => expect(screen.getByText('1–50 of 130')).toBeInTheDocument());

    // Drill into row 0 -> shows breadcrumbs -> jump back to root.
    await userEvent.click(screen.getByRole('button', { name: 'Drill into 0' }));
    await waitFor(() =>
      expect(screen.getByRole('navigation', { name: 'Variable path' })).toBeInTheDocument(),
    );
    await waitFor(() => expect(screen.getByText('"Seattle"')).toBeInTheDocument());
    await userEvent.click(
      within(screen.getByRole('navigation', { name: 'Variable path' })).getByRole('button', {
        name: 'records',
      }),
    );
    await waitFor(() =>
      expect(screen.queryByRole('navigation', { name: 'Variable path' })).toBeNull(),
    );

    // Escape closes the modal unless a sheet backdrop is above it.
    const backdrop = document.createElement('div');
    backdrop.className = 'sheet-backdrop';
    document.body.append(backdrop);
    await userEvent.keyboard('{Escape}');
    expect(onClose).not.toHaveBeenCalled();
    backdrop.remove();

    await userEvent.keyboard('{Escape}');
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('switches to Tree view with inline branch expansion and nested paging', async () => {
    const kernel = debugKernel({
      variables: (args: Record<string, unknown>) => {
        if (args.variablesReference === 1) {
          return {
            variables: [
              {
                name: 'items',
                value: 'Array(120)',
                type: 'Array',
                variablesReference: 2,
                indexedVariables: 120,
                collectionKind: 'array',
              },
            ],
            total: 1,
          };
        }
        const start = Number(args.start ?? 0);
        const count = Number(args.count ?? 100);
        return {
          variables: Array.from({ length: Math.min(count, Math.max(0, 120 - start)) }, (_, i) => ({
            name: String(start + i),
            value: `"v${start + i}"`,
            type: 'string',
            variablesReference: 0,
            entryKind: 'index',
          })),
          total: 120,
        };
      },
    });
    const obj: Variable = {
      name: 'state',
      value: 'Object',
      type: 'Object',
      variablesReference: 1,
      namedVariables: 1,
      collectionKind: 'object',
    };

    render(
      <VariableModal
        kernel={kernel}
        capabilities={basicCaps}
        variable={obj}
        rootPath={['state']}
        trusted={false}
        onClose={() => {}}
      />,
    );

    await waitFor(() =>
      expect(screen.getByRole('treegrid', { name: 'state tree' })).toBeInTheDocument(),
    );
    await userEvent.click(screen.getByRole('button', { name: 'Expand items' }));
    await waitFor(() => expect(screen.getByText('1–100 of 120')).toBeInTheDocument());
    await userEvent.click(screen.getByRole('button', { name: 'Next page of items' }));
    await waitFor(() => expect(screen.getByText('101–120 of 120')).toBeInTheDocument());
    expect(screen.getByText('"v100"')).toBeInTheDocument();
  });

  it('renders DataResource tables via RenderedTable in Table view for tabular variables', async () => {
    const kernel = debugKernel({
      richInspectVariables: () => ({
        data: {
          [DATA_RESOURCE_MIME]: {
            schema: {
              fields: [
                { name: 'moon', type: 'string' },
                { name: 'radiusKm', type: 'number' },
              ],
            },
            data: [
              { moon: 'Ganymede', radiusKm: 2634 },
              { moon: 'Io', radiusKm: 1821 },
            ],
            ganymede: { rows: 2, shown: 2 },
          },
          'text/plain': 'Ganymede 2634',
        },
        metadata: {},
      }),
    });
    const df: Variable = {
      name: 'moons',
      value: 'Table(2×2)',
      type: 'Table',
      variablesReference: 0,
      collectionKind: 'table',
      evaluateName: 'moons',
    };

    render(
      <VariableModal
        kernel={kernel}
        capabilities={basicCaps}
        variable={df}
        rootPath={['moons']}
        trusted={false}
        onClose={() => {}}
      />,
    );

    await waitFor(() => expect(screen.getByText('Ganymede')).toBeInTheDocument(), {
      timeout: 5000,
    });
    expect(screen.getByText('2634')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Table' })).not.toBeDisabled();
    expect(screen.getByRole('button', { name: 'Tree' })).toBeDisabled();
  });

  it('frames trusted HTML in Raw view, sanitizes untrusted HTML, toggles Plain text/Wrap, copies, and renders base64 images', async () => {
    const writeText = vi.fn(async () => {});
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText },
    });

    const htmlKernel = debugKernel({
      richInspectVariables: () => ({
        data: {
          'text/html': '<div><strong>Safe</strong><img src="x" onerror="bad=1"></div>',
          'text/plain': 'Raw plain text body',
        },
      }),
    });
    const htmlVar: Variable = {
      name: 'card',
      value: 'HTML',
      type: 'string',
      variablesReference: 0,
      evaluateName: 'card',
    };

    const { container, rerender } = render(
      <VariableModal
        kernel={htmlKernel}
        capabilities={basicCaps}
        variable={htmlVar}
        rootPath={['card']}
        trusted={true}
        onClose={() => {}}
      />,
    );

    // Primitives open in Raw view with Table & Tree tabs disabled.
    expect(screen.getByRole('button', { name: 'Table' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Tree' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Raw' })).toHaveAttribute('aria-pressed', 'true');

    // Trusted HTML uses sandboxed renderFrame iframe.
    await waitFor(() => expect(container.querySelector('iframe.gn-OutputFrame')).not.toBeNull(), {
      timeout: 5000,
    });

    // Switch to Plain text -> toggles Wrap -> Copy writes rich text.
    await userEvent.click(screen.getByRole('button', { name: 'Plain text' }));
    const pre = screen.getByText('Raw plain text body');
    expect(pre).toHaveClass('is-wrapped');
    const wrapBtn = screen.getByRole('button', { name: 'Wrap' });
    expect(wrapBtn).toHaveAttribute('aria-pressed', 'true');
    await userEvent.click(wrapBtn);
    expect(pre).not.toHaveClass('is-wrapped');

    await userEvent.click(screen.getByRole('button', { name: 'Copy raw text' }));
    expect(writeText).toHaveBeenCalledWith('Raw plain text body');
    expect(screen.getByRole('button', { name: 'Copy raw text' })).toHaveTextContent('Copied');

    // Untrusted HTML renders sanitized inline without an iframe and strips onerror.
    rerender(
      <VariableModal
        kernel={htmlKernel}
        capabilities={basicCaps}
        variable={{ ...htmlVar }}
        rootPath={['card']}
        trusted={false}
        onClose={() => {}}
      />,
    );
    await waitFor(() => expect(screen.getByText('Safe')).toBeInTheDocument(), { timeout: 5000 });
    expect(container.querySelector('iframe')).toBeNull();
    expect(container.querySelector('img')?.getAttribute('onerror')).toBeNull();

    // Base64 PNG renders an <img> tag.
    const imgKernel = debugKernel({
      richInspectVariables: () => ({
        data: { 'image/png': 'iVBORw0KGgo=', 'text/plain': 'PNG image' },
      }),
    });
    rerender(
      <VariableModal
        kernel={imgKernel}
        capabilities={basicCaps}
        variable={{
          name: 'plot',
          value: 'Plot',
          type: 'Image',
          variablesReference: 0,
          evaluateName: 'plot',
        }}
        rootPath={['plot']}
        trusted={false}
        onClose={() => {}}
      />,
    );
    await waitFor(() => expect(screen.getByRole('img', { name: 'plot' })).toBeInTheDocument());
    expect(screen.getByRole('img', { name: 'plot' })).toHaveAttribute(
      'src',
      'data:image/png;base64,iVBORw0KGgo=',
    );
  });

  it('shows error banner with Retry and refreshes live values', async () => {
    let fail = true;
    const kernel = debugKernel({
      inspectVariables: () => ({
        variables: [
          {
            name: 'arr',
            value: 'Array(1)',
            type: 'Array',
            variablesReference: 8,
            collectionKind: 'array',
          },
        ],
      }),
      variables: () => {
        if (fail) throw new Error('Kernel timeout');
        return {
          variables: [{ name: '0', value: '777', type: 'number', variablesReference: 0 }],
          total: 1,
        };
      },
    });
    const arr: Variable = {
      name: 'arr',
      value: 'Array(1)',
      type: 'Array',
      variablesReference: 8,
      collectionKind: 'array',
    };

    render(
      <VariableModal
        kernel={kernel}
        capabilities={basicCaps}
        variable={arr}
        rootPath={['arr']}
        trusted={false}
        onClose={() => {}}
      />,
    );

    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent('Couldn’t read entries: Kernel timeout');

    fail = false;
    await userEvent.click(within(alert).getByRole('button', { name: 'Retry' }));
    await waitFor(() => expect(screen.getByText('777')).toBeInTheDocument());
    expect(screen.queryByRole('alert')).toBeNull();
  });
});
