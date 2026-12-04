## 2026-12-03, Agent: data_query (#1157)

The built-in agent could read a data file's bytes with `file_read`, but not see what a CSV or Parquet file holds before writing a cell that reads it. `data_query` answers that: one read-only SQL statement on the DuckDB wasm engine the app already ships for the DuckDB console and the Data pane, with the answer's columns, types, a sample and the total row count.

Not MotherDuck's MCP server (the other obvious way to give an agent SQL): it is Python driving native DuckDB on a machine, so it can't run in the page, has no access to the notebook's workspace, and would send the person's data to a third party. The engine here is already bundled, reads the files through the same contents service the view uses, and keeps everything local.

### The hook

`packages/agent/src/types.ts` gains `DataQueryResult`; `packages/agent/src/tools.ts`'s `NotebookTarget` gains an optional

```ts
dataQuery?(sql: string, options: { maxRows: number; signal?: AbortSignal }): Promise<DataQueryResult | 'unavailable'>;
```

so the agent package never imports DuckDB: the app owns the engine and the files, as it does for `languageService`. `'unavailable'` means DuckDB can't run here, which the tool answers as `DuckDB is not available here: it needs workspace file access and, the first time, a network connection to fetch its engine.` The tool (`packages/agent/src/data-tool.ts`) formats the result as a header (`2 rows, 2 columns`), a `name (type)` header row and one line per row, cuts a value over 80 characters with `…`, adds `Showing the first N of M rows.` when it shows fewer, and `Read: <files>` last. No columns is `OK.`; a refusal is its message with ANSI stripped; an abort is `The request was stopped.` It asks for no approval, like `file_read`, because it writes nothing.

### Read-only, and why each rule

`src/lib/agent-data.ts` runs the hook. The SQL comes from a model, so:

- **One statement** (`statementsOf`): `select 1; drop table x` runs nothing, and says how many statements it found.
- **A keyword allow list** (`select with from describe summarize show`, or a `(` subquery): a statement that starts with anything else is refused by name (`data_query only reads: COPY is not allowed.`), and a dot command likewise. The list is what DuckDB needs to look at a file; every write, `ATTACH`, `INSTALL`, `LOAD`, `PRAGMA` and `SET` is outside it.
- **No URLs, absolute paths or `~`**: only files relative to the open notebook's folder, `..` allowed but never past the contents root, and the resolved path must be inside the agent's workspace root (as `file_read` confines it); anything else is refused. Wildcards are refused too, since each file has to be checked.
- **No extension autoload**: `SET autoinstall_known_extensions = false` and `SET autoload_known_extensions = false` run before the statement, so a file path that got past `filePaths` still can't make DuckDB fetch `httpfs` (or anything else) over the network.
- **A fresh session each call**, closed in `finally`: nothing carries over between calls, and closing the worker ends a query that's still running.

Files are read and registered by `registerWorkspaceFile`, factored out of `ConsoleSession.register` in `duckdb-console.ts` so the console and the tool read a file the same way, with the console's size message. A file that's missing is left for DuckDB to report, as the console does.

### Limits

`max_rows` defaults to 20 and is capped at 200; the engine streams at most that many rows (`fromStream`), so the rest stays in the worker. `total` comes from `select count(*) from (<sql>)` for SELECT-like statements; `DESCRIBE`, `SUMMARIZE` and `SHOW` count the rows they return. Types come from `describe select * from (<sql>)` as the console's table shows them, falling back to the Arrow field type's `toString()`. Each call has 15 seconds (`DATA_QUERY_TIMEOUT_MS`), and honours the run's abort signal; either one closes the engine and rejects with `The query did not finish in 15 seconds.` or `The request was stopped.`

The agent's module, DuckDB and all, loads on the first query (`App.tsx` imports `./lib/agent-data` inside the hook), so the page's start-up doesn't change.

### Tests

- `packages/agent/src/data-tool.test.ts`: the table and header in singular and plural, the row cap and `Showing the first` line, the 80-character cut, `Read:`, `OK.`, the clip of a huge result, a missing hook and `'unavailable'`, a rejection's message with ANSI stripped, stop before and during, the default 20 and the bounds, no approval asked, not in `RUNS_CODE`.
- `src/lib/agent-data.test.ts` with a fake engine: every refused keyword, two statements, a dot command, a URL, an absolute path, a wildcard, `..` past the contents root, a path outside the workspace root, a file over the size limit, a missing file left to DuckDB, autoload off before the query, the engine closed after success, an error, the timeout (fake timers) and an abort, and `'unavailable'` when `openEngine` fails and with no contents or no workspace root.
- `src/lib/agent-data.real.test.ts` on the real DuckDB wasm (Node blocking build): a CSV (`DESCRIBE` and a `SELECT` with a NULL shown as `NULL`, the total count right) and a Parquet file written with `COPY … (FORMAT parquet)`, plus a refused `COPY`.
- `src/App.test.tsx`: the wiring test asserts `target.dataQuery` is a function; a second test calls it with `drop table moons` and sees the refusal, which happens before DuckDB is touched — so the page needs no engine. The `'unavailable'` answer is covered in `agent-data.test.ts` rather than through `App`, where a backend without contents breaks the sidebar.
- `src/components/AgentPanel.test.tsx` and `apple/Tests/GanymedeTests/AgentInspectorTests.swift`: `data_query` shows as **Query data**. `packages/agent/src/skills.test.ts` now also checks that the skills name `data_query`, a tool the agent has.

### Commands

`npm run check` (types, notes, unreleased notes, lint, Prettier), `npm test` (3055 tests), `npm run build`, `node scripts/check-agent-skills.mjs`. The Apple test builds and runs in Xcode on CI, not here.

### Not done

The Apple inspector shows the query in its generic pretty-printed arguments rather than as a highlighted code block, as `kernel_execute` does for its code; the label and the test are in place. `data_query` is also not in `RUNS_CODE`, so it asks for no approval and no safety valve applies to it.

### By hand (#399)

On the Mac, with a CSV beside a notebook, ask the agent what columns the CSV has: it calls **Query data** without an approval card and answers from the result.
