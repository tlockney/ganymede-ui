# Brief: kernel code tools for the built-in agent (tlockney/ganymede-ui#1151)

Repo tlockney/ganymede-ui, branch `claude/project-thread-d62fy2` (from `main` after #1150's PR merged). Implement the whole issue; commit, don't push. Don't launch apps, take screenshots, run `defaults`, or change appearance. Read issues #1151 and #1148 with `gh` if you can; this brief is complete without them. Delete `HERMES_BRIEF.md` in your commit if it is in the tree.

## Goal

Let the built-in agent (`packages/agent`) ask the notebook's kernel about code before it edits or runs a cell, as an editor's language server would. Four read-only tools; nothing runs in the runtime, so none needs approval (`scopeForTool` returns `undefined` for them, as for `notebook_read`; don't add them to `RUNS_CODE`).

| tool | parameters | source |
|---|---|---|
| `code_check` | `code?: string`, `cell?: int` (exactly one) | cdp-kernel comm `cdp-kernel.diagnostics.v1` |
| `code_inspect` | `code: string`, `cursor?: int` | kernel `inspect_request` (any Jupyter kernel) |
| `code_complete` | `code: string`, `cursor?: int` | kernel `complete_request` (any Jupyter kernel) |
| `code_definition` | `cell: int`, `line: int`, `column: int` | cdp-kernel comm `cdp-kernel.language.v1`, op `definition` |

`cursor` is a code-point offset into `code`, default the end of `code` (so the agent can pass code that ends at the name it asks about, like `df.groupBy`). `line` and `column` are 1-based, column in code points. Say both in the tool descriptions.

## Design

### Agent side (packages/agent/src/tools.ts, or a new `packages/agent/src/code-tools.ts` imported by it)

- `code_inspect`: `kernel.requestInspect({ code, cursor_pos, detail_level: 0 })`. `cursor_pos` is in code points (Jupyter protocol 5.2+): convert nothing, but validate `0 <= cursor <= [...code].length`. Reply `status: 'ok'` and `found`: return `data['text/plain']` (strip ANSI escapes; reuse the existing strip helper if `tools.ts` has one), clipped like other output. Not found: `Nothing found at the cursor.` (not an error).
- `code_complete`: `kernel.requestComplete({ code, cursor_pos })`. Return the first 50 `matches`, one per line; when `metadata._jupyter_types_experimental` gives a type for a match, add it after a tab. Then a line `<n> more` when there were more. Also say the replaced range: `Replaces code points <cursor_start>-<cursor_end>.`
- Both: no kernel → `fail('The notebook has no running kernel.')`; a reply that isn't `ok` → `fail` with its `ename: evalue`; time out after `CODE_TOOL_TIMEOUT_MS = 10_000` → `fail('The kernel did not answer in 10 seconds.')`; honour the abort signal. The kernel may be busy running a cell: that's fine, the shell channel queues; the timeout covers it.
- `code_check` and `code_definition` go through a new optional `NotebookTarget` hook (the app owns the comms):

```ts
/**
 * The kernel's language service through the comms the editor already holds
 * (#1151), so there is one comm per kernel. Absent when the notebook's
 * kernel doesn't serve them (only cdp-kernel's TypeScript and JavaScript).
 */
languageService?(): AgentLanguageService | undefined;

export interface AgentLanguageService {
  /** Type errors in `code` against the cells that ran; `null` when the kernel can't tell yet. */
  check(code: string, signal?: AbortSignal): Promise<KernelDiagnostic[] | null | 'unavailable'>;
  /** Where the name at `cursor` (code points) of notebook cell `cell` is defined. */
  definition(cell: number, cursor: number, signal?: AbortSignal): Promise<DefinitionSpot[] | null | 'unavailable'>;
}
export type KernelDiagnostic = { start: number; end: number; severity: 'error' | 'warning' | 'info'; code?: number; message: string };
export type DefinitionSpot = { cell: number; start: number; end: number }; // notebook cell index, code points in that cell's source
```

- `code_check`: `cell` reads that cell's current source (must be a code cell; `fail` otherwise or out of range). Hook missing or `'unavailable'` → `fail('Type checking is not available on this kernel: it needs a TypeScript or JavaScript cdp-kernel notebook with type errors turned on (Settings > Editor).')` (check the setting's real name in `src/lib/type-errors.ts` / Settings and use it). `null` → `text('The kernel can\'t tell yet (TypeScript may still be loading, or the check went over its budget). Try again shortly.')`. Otherwise convert each diagnostic's code-point `start` to 1-based line and column in the checked code and return lines like `3:14 error TS2339: Property 'x' does not exist on type 'Y'.`, or `No type errors.`
- `code_definition`: validate the cell is a code cell; convert (`line`, `column`) to a code-point offset in its source (`fail` when out of range). Hook missing or `'unavailable'` → `fail('Go to definition is not available on this kernel: it needs a TypeScript or JavaScript cdp-kernel notebook.')`. `null` or `[]` → `text('No definition found in the notebook.')`. Otherwise `cell <i>, line <l>, column <c>` per spot (convert `start` with the spot cell's current source), plus that line's text trimmed to 200 characters.
- Put the code-point/line-column helpers in one place with tests; `src/lib/type-errors.ts` already has `codePointToOffset` (and language-service has `offsetToCodePoint`): the agent package can't import `src/`, so write small equivalents in the agent package and test them with non-ASCII text (`é`, CJK, an emoji surrogate pair) on several lines.

### App side

- `src/lib/type-errors.ts`: `attachTypeErrors` returns an object that, besides disposing, can `check(code, signal)`: send `{ request, code }` on its existing comm and resolve with the answer's `diagnostics` (array → raw entries mapped to `KernelDiagnostic`, keeping code-point `start`/`end`; `null` → `null`), `'unavailable'` when the comm isn't open, `null` on timeout (`LANGUAGE_TIMEOUT_MS`-style 10 s) or abort. Its own per-cell marking must not take these answers: match on the request number, as it already does per cell.
- `src/lib/language-service.ts`: `LanguageService` gains `definitionAt(cell: Cell, cursorCodePoint: number, signal?)` returning the raw `toLocations` result mapped back to code cells, or `'unavailable'` when `!link.isOpen`, `null` on no answer. Reuse `ask` and `toLocations`; don't move the editor's `goToDefinition` behaviour.
- `src/components/NotebookPane.tsx`: build an `AgentLanguageService` from the pane's type-errors handle and language service (`src/lib/language-editor.ts` creates the latter): map notebook cell index ↔ the code-cell index the comm uses, and back for the answer. Expose it on the pane handle as `languageService?(): AgentLanguageService | undefined`, returning `undefined` when the kernel isn't one the comms serve (`LANGUAGES` in `kernel-comm.ts`).
- `src/App.tsx`: wire `languageService` in the agent target next to `runCells`, reading the current pane when called.
- Pane handle types: the agent package exports the types; the app imports them from `@ganymede/agent` (or however `RunCellsResult` is imported today).

### Labels

- `src/components/AgentPanel.tsx` `toolLabel`: `code_check` → `Check code`, `code_inspect` → `Inspect name`, `code_complete` → `Complete code`, `code_definition` → `Find definition`.
- `apple/Sources/Ganymede/AgentInspector.swift` `displayName`: the same.

### Skill

`packages/agent/skills/typescript-notebooks/SKILL.md`: add a short section "Check before you run": when a cell uses an API you haven't used in this notebook, `code_check` it (or `code_inspect` the name) before `notebook_run_cells`; `code_complete` on `obj.` lists members; `code_definition` finds where a name came from in earlier cells. Say these need a TypeScript cdp-kernel notebook for `code_check`/`code_definition`, while `code_inspect`/`code_complete` work on any kernel. Run `npx prettier --write` on it.

## Tests

Agent package (vitest, fake kernel like `tools.test.ts`):
- `code_inspect`/`code_complete`: found, not found, error reply, no kernel, timeout (fake timers), abort; cursor default (end in code points), cursor out of range; non-ASCII code where code points ≠ UTF-16 units (cursor sent unchanged in code points); complete's 50 cap with `<n> more`, types from `_jupyter_types_experimental`, replaced range.
- `code_check`: by `code` and by `cell`; neither or both given; markdown cell; no hook; `'unavailable'`; `null`; diagnostics converted to line:column on multi-line non-ASCII code; `No type errors.`
- `code_definition`: out-of-range line/column; markdown cell; no hook; `'unavailable'`; `null`/`[]`; spots converted using the target cell's source.
- policy: `scopeForTool` is `undefined` for all four; none in `RUNS_CODE`; they run without calling `approve` (copy the `notebook_read` no-approval test).
- `skills.test.ts`: the tool-name prefixes list gains `code_`, so the skill test covers these names (the journal test checks only the journal skill: add the same check for `typescript-notebooks`).

App side:
- `src/lib/type-errors.test.ts`: `check` sends on the comm, resolves with diagnostics, `null`, `'unavailable'` when closed, timeout, and doesn't disturb the per-cell marks (a cell check and an agent check in flight together each get their own answer).
- `src/lib/language-service.test.ts`: `definitionAt` answer, `'unavailable'`, timeout.
- NotebookPane: if the handle has tests, one for the cell-index mapping with a Markdown cell between code cells.
- Real kernel: the issue asks for a test against a real cdp-kernel for `code_check` and `code_definition`. The existing one is the Playwright spec `e2e/language-features.spec.ts` (server's `cdp-node` kernel). If you can add an e2e test there that exercises the new `check`/`definitionAt` paths through the app without adding new production surface (no window hooks), do it; otherwise don't add one, and say in the dev log under "Not done" that the real-kernel test needs a way to drive the agent in e2e. Don't run `npm run e2e` (it needs a server); if you add a spec, make sure `tsc -p e2e` passes.

## Docs

- `docs/apps.md`: in the existing `**Unreleased.**` Agent note (around line 373), one sentence: the agent can ask the kernel to check code for type errors, describe or complete a name, and find a definition (type errors and definitions on TypeScript cdp-kernel notebooks), with no approval since nothing runs.
- Dev log `docs/notes/2026-12-03-agent-code-tools.md`, heading `## 2026-12-03, Agent: kernel code tools (#1151)` (use the date you commit). Why not Pi's LSP extensions (Node-only `pi-coding-agent` extensions that spawn language servers; the agent runs in the page), the hooks, the code-point conventions, the refusal table, tests, commands, "Not done" if any, and a "By hand" line for #399: in a TypeScript notebook, ask the agent to check a cell with a type error and to find where a function used in a later cell is defined.

## Commands (run all)

```sh
npm ci && npm run check && npm test && npm run build && node scripts/check-agent-skills.mjs
```

`npm run check` includes lint and `prettier --check .`: run `npx prettier --write` on every file you add or change before committing.

Commit with a message starting `Agent: kernel code tools (#1151)` and a body ending `Closes #1151`.
