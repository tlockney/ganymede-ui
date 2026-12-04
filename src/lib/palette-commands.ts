import { EXPORT_FORMATS, EXPORT_LABELS } from './export';

/**
 * The palette's fixed commands that are not in the shortcuts table (#1169):
 * each gets a row in Settings › Shortcuts, with no key until the person
 * assigns one. The palette takes its label and group for these rows from
 * here too, so the two can't drift apart. The state-dependent labels (View
 * as Journal, Open as Notebook) stay in `palette.ts`; the label here is
 * the neutral one Settings shows.
 *
 * Left out: the per-item rows (open a recent notebook or console, change
 * the kernel to each kernel), the app's own `app:` commands (the app runs
 * those on its menus' keys), and the commands that already have a row in
 * `SHORTCUTS`.
 */
export type PaletteCommand = {
  /** The page command it runs. */
  id: string;
  /** Its fixed argument: the format of an export row. */
  arg?: string;
  label: string;
  /** The palette's group for it, and Settings' section. */
  group: string;
};

export const PALETTE_COMMANDS: readonly PaletteCommand[] = [
  { id: 'new-notebook', label: 'New Notebook', group: 'File' },
  { id: 'open-examples', label: 'Open Example Notebooks', group: 'File' },
  { id: 'new-duckdb-console', label: 'New DuckDB Console', group: 'File' },
  { id: 'clear-recent-consoles', label: 'Clear Recent Consoles', group: 'File' },
  { id: 'rename', label: 'Rename Notebook…', group: 'File' },
  { id: 'download', label: 'Download Notebook', group: 'File' },
  { id: 'publish', label: 'Publish as Web Page…', group: 'File' },
  ...EXPORT_FORMATS.map(f => ({
    id: 'export',
    arg: f,
    label: EXPORT_LABELS[f],
    group: 'File',
  })),
  { id: 'trust', label: 'Trust Notebook', group: 'File' },
  { id: 'notebook-access', label: 'Notebook Access…', group: 'File' },

  { id: 'run-all', label: 'Run All Cells', group: 'Cell' },
  { id: 'run-with-params', label: 'Run with Parameters…', group: 'Cell' },
  { id: 'clear-outputs', label: 'Clear All Outputs', group: 'Cell' },
  { id: 'insert-code', label: 'Insert Code Cell', group: 'Cell' },
  { id: 'insert-markdown', label: 'Insert Markdown Cell', group: 'Cell' },
  { id: 'expand-source', label: 'Expand Source', group: 'Cell' },

  { id: 'interrupt', label: 'Interrupt Kernel', group: 'Kernel' },
  { id: 'restart', label: 'Restart Kernel', group: 'Kernel' },

  { id: 'toggle-journal', label: 'Toggle Journal View', group: 'View' },
  { id: 'toggle-variables', label: 'Show or Hide Variables', group: 'View' },
  { id: 'toggle-agent', label: 'Show or Hide Agent', group: 'View' },
  { id: 'toggle-type-errors', label: 'Show or Hide Type Errors', group: 'View' },
  { id: 'toggle-live-markdown', label: 'Show or Hide Live Markdown Preview', group: 'View' },
  { id: 'toggle-wrap-code', label: 'Wrap Code', group: 'View' },

  { id: 'show-settings', label: 'Settings…', group: 'App' },
  { id: 'connect', label: 'Connect to a Server…', group: 'App' },
];

/** The id of a palette command's row in the shortcuts overrides: `palette:<id>[:<arg>]`. */
export const paletteRowId = (c: { id: string; arg?: string }): string =>
  c.arg === undefined ? `palette:${c.id}` : `palette:${c.id}:${c.arg}`;

/** The palette groups that have a row, in the table's order. */
export const PALETTE_GROUPS: readonly string[] = [...new Set(PALETTE_COMMANDS.map(c => c.group))];
