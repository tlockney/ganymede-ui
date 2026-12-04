# Brief: `data_query` for the built-in agent (tlockney/ganymede-ui#1157)

Repo tlockney/ganymede-ui, branch `claude/project-thread-d62fy2` (from `main`; #1151 is merged). Implement the whole issue; commit early and often (the run has a turn cap, and uncommitted work is lost to the next run). Don't push (the runner does). Don't launch apps, take screenshots, run `defaults`, or change appearance. Read issues #1157 and #1148 with `gh` if you can; this brief is complete without them. Delete `HERMES_BRIEF.md` in your commit if it is in the tree.

## Goal

Let the built-in agent (`packages/agent`) look at data files with SQL before it writes cells, on the DuckDB wasm engine the app already ships for the DuckDB console and the Data pane. Read-only, no approval (like `file_read`).

## Agent side (`packages/agent/src/data-tool.ts`, registered next to the code tools)

New optional `NotebookTarget` hook (types in `packages/agent/src/types.ts`, documented like `languageService`):

```ts
/**
 * Runs one read-only SQL statement on a fresh in-app DuckDB session, with
 * the files it names read from the workspace relative to the open
 * notebook's folder (#1157). `'unavailable'` when DuckDB can't run here
 * (offline before its files were cached, or no workspace file access).
 * Rejects with what to tell the agent when the statement is refused, a
 * file can't be read, or DuckDB reports an error.
 */
dataQuery?(sql: string, options: { maxRows: number; signal?: AbortSignal }): Promise<DataQueryResult | 'unavailable'>;

export interface DataQueryResult {
  columns: { name: string; type: string }[]; // DuckDB's type names, as DESCRIBE gives them
  rows: string[][];                            // first maxRows rows, each value as text ('NULL' for null)
  total: number;                               // rows in the whole result
  files: string[];                             // workspace paths it read
}
```

Tool `data_query`:

- parameters `obj({ sql: str(), max_rows: opt(int({ minimum: 1, maximum: 200 })) })`, default `max_rows` 20; `replay: 'safe'`; not in `RUNS_CODE`; `scopeForTool` returns `undefined` (copy the code tools' no-approval test).
- description: "Run one read-only SQL query (SELECT, WITH, FROM, DESCRIBE, SUMMARIZE, SHOW) on the in-app DuckDB engine to look at a data file before writing cells: its columns, types, a sample, counts. Files are paths in quotes relative to the open notebook's folder, e.g. `SELECT * FROM 'sales.csv' LIMIT 5` or `DESCRIBE 'data/events.parquet'`. Each call starts a fresh session; nothing carries over. No network. Put the query you keep in a notebook cell with jupyter.sql so the notebook shows the work."
- Hook missing or `'unavailable'` → `fail('DuckDB is not available here: it needs workspace file access and, the first time, a network connection to fetch its engine.')`.
- Hook rejects → `fail(<message>)` (DuckDB's message as is; strip ANSI with `./ansi`).
- Abort → `fail('The request was stopped.')` (as the code tools; check `signal.aborted` after the await too).
- Output (`text`, through `clip`): a header line `<total> rows, <n> columns` (singular forms right), then a plain text table: column header `name (type)` separated by ` | `, one line per row, values over 80 characters cut with `…`; then `Showing the first <shown> of <total> rows.` when rows were left out. `Read: <files joined by ', '>` last when files were read. Zero columns (a statement with no result set) → `OK.`
- Timeout: the app side owns it (below); the tool honours the signal only.

## App side (`src/lib/agent-data.ts`, wired in `src/App.tsx` next to `languageService`)

`createAgentDataQuery(deps)` returns the hook. Reuse the console's pieces in `src/lib/duckdb-console.ts`; don't copy them:

1. **One statement, read-only.** `statementsOf(sql)` must give exactly one statement (else reject `Give one statement; this has <n>.`). Its first keyword, after comments (the module has `withoutComments`/`pieces`; export what you need), must be one of `select with from describe summarize show` or `(`; else reject `data_query only reads: <KEYWORD> is not allowed.` Test each of `COPY ATTACH INSTALL LOAD CREATE INSERT UPDATE DELETE SET PRAGMA CALL EXPORT IMPORT DETACH USE`, a dot command, and `select 1; drop table x`.
2. **Files.** For each of `filePaths(sql)`: `locate(written, notebookFolder, true)` (paths relative to the contents root, `..` allowed but not past it). `{ other }` for a URL, an absolute path or `~` → reject `<written>: only workspace files can be read, not URLs or absolute paths.` (wildcards are `other` too: reject `<written>: wildcards aren't supported; name each file.`). `{ outside }` → reject `<written> is outside the workspace.` A local path outside the agent's workspace root (`workspaceRoot()`, as `file_read` confines it: the path must equal the root or start with `root + '/'`; an empty root allows all) → the same outside message. Read it with the console's `readBytes(backend, path, limitFor(kind), true)` and its size message, and `engine.register(written, bytes)` under the name as written, as `ConsoleSession.register` does. Factor `register`'s read-and-register part into an exported function both use rather than copying it.
3. **Engine.** A fresh engine per call through `openEngine(kernelModules)` from `src/lib/parquet.ts` (dynamic import, as `DuckdbConsole.tsx` does, so DuckDB stays out of the main bundle), closed in `finally`. Before the query: `SET autoinstall_known_extensions = false; SET autoload_known_extensions = false;` (one `query` each) so a URL that slips past `filePaths` can't load httpfs. If `openEngine` throws because DuckDB isn't cached/offline or the build lacks it (`duckdbFilesState()` in `duckdb-files.ts` says which), resolve `'unavailable'`; also `'unavailable'` when the backend has no contents.
4. **Run.** `total` from `select count(*) from (<sql>)` for SELECT-like statements (DESCRIBE/SUMMARIZE/SHOW: count the rows returned). Rows: `engine.stream(<sql>, maxRows)` (or `query`) and `fromStream`, then each value as text the way the console's table shows it (`resultTable`/`cellOf`, or `String(plain(v))`; `null` → `NULL`). Column types from `describe select * from (<sql>)` as `forDisplay` does; when describe fails, use the Arrow field type's `toString()`.
5. **Timeout** 15 s (`DATA_QUERY_TIMEOUT_MS`), and the abort signal: on either, close the engine (terminating the worker ends the query) and reject `The query did not finish in 15 seconds.` / `The request was stopped.`
6. Wire in `App.tsx`: `dataQuery: (sql, options) => <the hook built with the current backend, the shown notebook's path folder, and the session's workspace root>`, reading refs when called (as the other hooks do).

## Labels and skills

- `src/components/AgentPanel.tsx` `toolLabel`: `data_query` → `Query data`. `apple/Sources/Ganymede/AgentInspector.swift` `displayName`: the same, with a test in `AgentInspectorTests.swift` next to the code tools'.
- `packages/agent/skills/typescript-notebooks/SKILL.md` and the journal skill copy (`packages/agent/skills/journal/SKILL.md`, in the step where it reads the data first): one or two sentences: use `data_query` to check a file's columns, types and a sample before writing cells (`DESCRIBE 'file.csv'`, `SELECT * FROM 'file.csv' LIMIT 5`), and still put the query you keep in a cell with `jupyter.sql`. Don't change `journal/UPSTREAM.json`. `skills/README.md`'s tool list gains `data_query`. `skills.test.ts` already checks named tools exist.
- `docs/apps.md`: in the existing `**Unreleased.**` Agent note, one sentence: the agent can query data files in the workspace with read-only SQL on the in-app DuckDB, with no approval. In the same paragraph, reword "type errors need type errors on" to "type errors need View > Show or Hide Type Errors on" (a reviewer nit carried from #1175).

## Tests

Agent (`packages/agent/src/data-tool.test.ts`, stand-in hook): output table and header (singular/plural), the row cap and `Showing the first` line, the 80-character cut, `Read:` line, `OK.` for no columns, clip of a huge result, missing hook and `'unavailable'`, a rejection's message (with ANSI stripped), stop before and during, `max_rows` default 20 passed to the hook and bounds, no approval asked (`approve` never called), not in `RUNS_CODE`.

App (`src/lib/agent-data.test.ts`, fake engine + `fakeBackend`/`fakeServices` from `src/test/fakes`): each refused keyword, two statements, a dot command, a URL, an absolute path, a wildcard, `..` past the contents root, a path outside the workspace root, a file over the size limit, a missing file left to DuckDB, extension autoload turned off before the query, engine closed after success, error, timeout (fake timers) and abort, `'unavailable'` when `openEngine` fails offline and with no contents.

Real engine (`src/lib/agent-data.real.test.ts`, `// @vitest-environment node`, the Node blocking build as `duckdb-console.real.test.ts` builds it): a CSV (`DESCRIBE` and `SELECT ... LIMIT`, total count right, NULL shown) and a Parquet file (write one with `COPY (select ...) TO 'x.parquet' (FORMAT parquet)` on a scratch engine, read its bytes back with `db.copyFileToBuffer`, or reuse a Parquet fixture if the repo has one).

`App.test.tsx`: the big agent wiring test asserts `target.dataQuery` is a function; one test that with no contents it resolves `'unavailable'` (or the hook is undefined, whichever you pick; say which in the dev log).

## Docs

Dev log `docs/notes/2026-12-04-agent-data-query.md`, heading `## 2026-12-04, Agent: data_query (#1157)` (use the date you commit): why not MotherDuck's MCP server (Python on native DuckDB; can't run in the page), the hook, the read-only rules and why each (one statement, keyword allow list, no URLs, no extension autoload, fresh session), limits and timeout, tests, commands, "Not done" if any, and a "By hand (#399)" line: on the Mac, with a CSV beside a notebook, ask the agent what columns the CSV has; it calls **Query data** without an approval card and answers from the result.

## Commands (run all)

```sh
npm ci && npm run check && npm test && npm run build && node scripts/check-agent-skills.mjs
```

`npm run check` includes lint and `prettier --check .`: run `npx prettier --write` on every file you add or change before committing. Don't run `npm run e2e`.

Commit with a message starting `Agent: data_query on the in-app DuckDB (#1157)` and a body ending `Closes #1157`.
