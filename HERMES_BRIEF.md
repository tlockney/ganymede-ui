# Brief: notebook_run_all, collapse and notebook_publish for the built-in agent (tlockney/ganymede-ui#1150)

Repo tlockney/ganymede-ui, branch `claude/project-thread-d62fy2` (reset from `main`; #1155 is merged). Implement the whole issue; commit, don't push. Don't launch apps, take screenshots, run `defaults`, or change appearance. Read issue #1150 and tracking issue #1148 with `gh` if you can; this brief is complete without them.

## Goal

The built-in agent (`packages/agent`, Pi Durable in the app's page) can't finish or publish a journal: its `journal` skill (`packages/agent/skills/journal/SKILL.md`, steps 18-21) asks the person to restart the kernel and to use Publish as Web Page. Add three things:

1. `notebook_run_all`: restart the kernel, run every cell in order, stop at the first error, report it.
2. `notebook_edit` gains `collapse` for code cells (sets `metadata.jupyter.source_hidden`).
3. `notebook_publish`: make the server's self-contained page for the open notebook and write it beside it as `published/<name>.html`.

Then update the journal skill to use them.

## Design

### 1. `notebook_run_all` (packages/agent/src/tools.ts)

New optional `NotebookTarget` hook, documented like `runCells`:

```ts
/**
 * Restart the kernel, then run every cell in order through the UI, stopping
 * at the first error (#1150). Rejects when the restart fails; the cells
 * don't run then. When omitted, `notebook_run_all` restarts `kernel()` and
 * runs each code cell's source against it.
 */
restartAndRunAll?(signal?: AbortSignal): Promise<RunCellsResult>;
```

Tool:

- name `notebook_run_all`, parameters `obj({})`, `executionMode: 'sequential'`.
- description: "Restart the open notebook's kernel and run every cell in order, top to bottom, updating outputs in the notebook. Stops at the first error and reports it. Restarting clears every variable. Use it to check that the notebook reproduces from a clean start."
- Refusals (each `fail(...)`, `recordResult(false)` where `notebook_run_cells` records):
  | case | message |
  |---|---|
  | no notebook | `No notebook is open.` |
  | read-only | `This notebook is read-only; running cells is disabled.` (same as `notebook_run_cells`) |
  | no cells | `The notebook has no cells.` |
  | no hook and no kernel | `The notebook has no running kernel.` |
  | hook rejects | `Could not restart the kernel and run all cells: <message>` |
- With the hook: `await target.restartAndRunAll(signal)`, then `formatRunCellsOutput(result)`; prefix the text with `Restarted the kernel. ` (on success and failure; not when the restart itself failed). `text` on ok, `fail` otherwise.
- Without the hook: `await kernel.restart()` (a rejection is the "Could not restart" failure), then the same loop as `notebook_run_cells`' fallback over every index. Factor that loop out of `notebook_run_cells` into one function both tools call, rather than copying it.
- Approval: add `notebook_run_all` to `RUNS_CODE`, and to `scopeForTool` in `policy.ts` as `'kernel'` (same rule as `notebook_run_cells`). Check every other place that lists `notebook_run_cells` for policy, approvals, replay or safety valves (`grep -rn notebook_run_cells packages src apple`) and add `notebook_run_all` wherever the same rule should apply.

App side:

- `src/components/NotebookPane.tsx`: add `restartAndRunCells?(signal?: AbortSignal): Promise<RunCellsResult>` to the pane handle, next to `runCells`. Implement it from the existing pieces: `await restartKernel()` (let it throw; don't wrap it in `reportRun`, which turns errors into a notice), then `runCells(<every index>, signal)`. Keep the same guards `runCells` has (journal view, `away()`), returning `{ ok: false, results: [], error }` where `runCells` does.
- `src/App.tsx`: wire `restartAndRunAll` in the agent target next to `runCells` (line ~1540), with the same "No notebook is open." result when the pane has none.

### 2. `collapse` on `notebook_edit`

- New parameter `collapse: opt(bool())`. Description addition: "`collapse: true` hides a code cell's source behind its outputs (helper cells), `false` shows it again."
- Valid with `insert` and `replace` of a code cell. `fail('collapse applies only to code cells.')` for a Markdown cell (inserted or existing) and `fail('collapse does not apply to delete.')` for `delete`.
- `replace` with `collapse` set and no `source`: keep the cell's source (today a missing source sets `''`; keep that when `collapse` is absent). The proposal (`proposeEdit`) then has `proposedSource` = the original source.
- Setting it: `true` sets `metadata.jupyter.source_hidden = true`, keeping other keys under `jupyter`; `false` deletes `source_hidden` and deletes `jupyter` if it is then empty. Use the shared cell's metadata API (`getMetadata`/`setMetadata`/`deleteMetadata` on `ISharedCell`, as `markAgentCell` does for its key).
- Result text gains ` (collapsed)` or ` (expanded)` when `collapse` was given.
- `notebook_read`'s cell description (`describeCell`) adds `collapsed` for a code cell with `source_hidden: true`, so the agent can see it.

### 3. `notebook_publish`

New optional `NotebookTarget` hook:

```ts
/**
 * The open notebook as one self-contained web page, made by the server from
 * the saved file after saving unsaved edits (#1150), as Publish as Web Page
 * does. Absent on backends that can't publish (only a Ganymede server can).
 */
publishPage?(options: { code: 'folded' | 'shown' | 'hidden'; byline: string; copy: boolean }): Promise<string>;
```

Tool:

- name `notebook_publish`, parameters `obj({ code: opt(oneOf(['folded', 'shown', 'hidden'])), byline: opt(str()) })`, sequential.
- description: "Publish the open notebook as one self-contained web page, written beside it as published/<name>.html. code: folded (default), shown or hidden. Saves unsaved edits first. Only on a Ganymede server."
- Defaults as `src/lib/publish.ts`'s `defaultOptions`: code `folded`, byline = today's date as `defaultByline` writes it (`3 December 2026`), `copy` true unless code is `hidden`. Copy `defaultByline`'s three lines into the agent package (it can't import from `src/`); a test pins the format.
- Refusals: no notebook (`No notebook is open.`); no `publishPage` hook (`Publishing needs a Ganymede server; this notebook's backend can't make the page.`); no `contents()` or a `null` workspace root (`Workspace file access is not available.`); no `notebookPath()` (`The notebook has no saved path to publish beside.`); the hook rejects (`Could not publish: <message>`); the write fails (`Could not write "<shown path>": <message>`).
- A read-only notebook may publish: it has no unsaved edits, so nothing saves. Say so in a code comment.
- Path: `<notebook folder>/published/<name>.html`, where `<name>` is the notebook's base name without `.ipynb` (as `pageName`). Resolve it with `resolveWorkspacePath` against `workspaceRoot()` exactly as `file_write` does, and refuse if it falls outside the root. Factor `file_write`'s text-save branch into a helper both tools use; don't copy it. The contents manager creates the `published` folder if needed? Check: if `contents.save` to a missing folder fails on the in-app and Ganymede backends, create it first with `contents.newUntitled({ path: folder, type: 'directory' })` + rename, or the backend's mkdir; test whichever you pick.
- Result: `Published <shown path> (code <mode>).`
- Approval: add to `RUNS_CODE` and `scopeForTool` as `'file_write'` (it writes a workspace file). Same grep as above.

App side:

- `src/components/NotebookPane.tsx`: add `publishedPage(opts: PublishOptions): Promise<string>` to the pane handle, sharing the body of `publish` (`await saveForServer(); return fetchPublished(backend, saver.path, opts)`); `publish` then calls it and downloads.
- `src/App.tsx`: wire `publishPage` in the agent target only when `publishAvailable(backend)`; otherwise leave it `undefined` so the tool refuses. It must read the current backend when called, not when the session was made (see how the other hooks read refs).

### Labels (web and Apple)

- `src/components/AgentPanel.tsx`: `toolLabel` gets `notebook_run_all` → `Run all cells`, `notebook_publish` → `Publish notebook`. `approvalTitle` gets `notebook_run_all` → `Restart and run all cells?`, `notebook_publish` → `Publish notebook as a page?`. `formatArgs` shows `notebook_publish`'s args as `Code: <mode>` plus `Byline: <byline>` when given (JSON otherwise is fine for `notebook_run_all`'s `{}`: show `All cells, after a kernel restart` instead).
- `apple/Sources/Ganymede/AgentInspector.swift`: the same strings in `title` and `displayName` (and wherever the Swift side mirrors `formatArgs`, if it does).

### Journal skill (packages/agent/skills/journal/SKILL.md, typescript.md, python.md)

- Step 18: replace "Ask the person to restart the kernel ... then run every code cell in order with one `notebook_run_cells` call" with "Run `notebook_run_all`: it restarts the kernel and runs every cell in order. Fix anything that fails and run it again, or say plainly why it can't reproduce." Keep the rest of the step.
- Collapse: wherever the skill says helper cells go near the top (search "helper"), add: insert or update them with `collapse: true` so the page shows their output, not their code. Match the plugin's wording at `plugins/ganymede-journal/skills/journal/SKILL.md` in tlockney/ganymede for this where it fits (`gh api repos/tlockney/ganymede/contents/plugins/ganymede-journal/skills/journal/SKILL.md --jq .content | base64 -d`).
- Step 20: "finish it first (18-19), then run `notebook_publish` (code folded unless the person asks otherwise) and give them the page's path. On a backend that can't publish, tell them Publish as Web Page needs a Ganymede server." Step 21's check stays, and now comes before the `notebook_publish` call: reorder so 20 is the check and 21 publishes.
- Search typescript.md and python.md for "restart" and "Publish as Web Page" and update them the same way.
- Don't change `UPSTREAM.json` (it hashes the plugin's files, not this copy).
- `packages/agent/skills/README.md`: the list of tools the copy maps onto gains `notebook_run_all` and `notebook_publish`.

The tool-name test in `packages/agent/src/skills.test.ts` already checks every backticked `notebook_*` name in the journal skill against the agent's tools, so it covers the new names once they exist.

## Tests (vitest; follow the patterns in packages/agent/src/tools.test.ts and policy.test.ts)

`notebook_run_all`:
- refusals: no notebook, read-only, no cells, no hook and no kernel, hook rejects (message, no "Restarted" prefix).
- with the hook: returns `Restarted the kernel. ` + the formatted results; a failing cell gives `isError` and the stop index.
- fallback: calls `kernel.restart()` once before any execute, then executes code cells in order and skips Markdown; a restart rejection runs nothing.
- `scopeForTool('notebook_run_all') === 'kernel'`; it is in `RUNS_CODE`; the approval flow asks for it like `notebook_run_cells` (copy the existing approval test for `notebook_run_cells`).

`collapse`:
- insert code cell with `collapse: true` sets `jupyter.source_hidden`; with existing `jupyter` keys, they're kept.
- replace with only `collapse: false` keeps the source, removes `source_hidden`, and removes an emptied `jupyter`.
- Markdown (insert and existing) and delete fail with the messages above.
- with `proposeEdit`, the proposal's `proposedSource` equals the original when only `collapse` is given.
- `notebook_read` shows `collapsed`.

`notebook_publish`:
- refusals: no notebook, no hook, no contents, null root, no notebook path, hook rejects, write fails.
- writes `<folder>/published/<name>.html` with the page text; notebook at the root writes `published/<name>.html`; a notebook path with spaces.
- defaults: code `folded`, `copy: true`, byline in `defaultByline`'s format (use a fixed date via `vi.useFakeTimers`/`setSystemTime`); `code: 'hidden'` sends `copy: false`.
- a path outside the workspace root is refused (use a root and a notebook path that would escape with `..` if the helper didn't resolve).
- read-only notebook publishes.
- `scopeForTool('notebook_publish') === 'file_write'`; in `RUNS_CODE`.

App side:
- `src/components/AgentPanel.test.tsx` (or where `toolLabel`/`approvalTitle` are tested): the new labels and titles.
- If `NotebookPane` has tests for `runCells` or `publish` on its handle, add matching ones for `restartAndRunCells` (restart then all indices; a restart failure rejects and runs nothing) and `publishedPage`.
- Swift: if `AgentInspector` titles/names have XCTests, add the two tools there.

## Docs

- `docs/apps.md`: in the existing `**Unreleased.**` note about the Agent tab (around line 373), add one sentence: the agent can restart the kernel and run every cell, collapse helper cells, and publish the notebook as a page beside it (on a Ganymede server), each with the same approval as running cells or writing a file. No new note: that note already covers the unreleased agent.
- Dev log: new file `docs/notes/2026-12-03-agent-run-all-publish.md`, starting `## 2026-12-03, Agent: run all, collapse and publish (#1150)`. What changed, why (the journal skill's Finish and Publish steps), the hooks, the approval scopes, the refusal table, tests, commands run. Follow the style of `docs/notes/2026-12-03-agent-skills.md`. Never edit `docs/notes.md`.
- Mac by-hand check: don't edit issue #399 (no `gh` writes). Put the line you'd add in the dev log under "By hand" so the thread can add it: ask the agent to journal a CSV and publish it; the kernel restarts, all cells run, helper cells show collapsed in the notebook, `published/<name>.html` appears beside it and opens.

## Commands (run all; they are what CI's build job runs)

```sh
npm ci && npm run check && npm test && npm run build && node scripts/check-agent-skills.mjs
```

`npm run check` includes lint and `prettier --check .`: run `npx prettier --write` on every file you add or change (Markdown too) before committing. Don't run `npm run e2e`.

Commit with a message starting `Agent: notebook_run_all, collapse and notebook_publish (#1150)` and a body ending `Closes #1150`.

## Before you commit

Delete `HERMES_BRIEF.md` (this file) in your commit: it must not reach the PR.
