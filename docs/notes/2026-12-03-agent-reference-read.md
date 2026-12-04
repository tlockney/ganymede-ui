## 2026-12-03, Agent: reference_read (#1158)

The built-in agent can read the cell API reference the app already bundles
for Help > API Reference: the `jupyter` page, widgets and comms, and
`device`, at the package versions this build ships, offline. It was a gap:
the `typescript-notebooks` skill is a guide, not the API. It names the
common helpers and leaves out most options, and there was nothing to read
when a cell needed `jupyter.host`'s call signature or `device.share`'s
options.

### How the pages reach the agent

`packages/agent` never imports `virtual:reference-docs`, so it stays a
plain package and the Markdown stays where the app puts it:

- `ReferencePage` (`packages/agent/src/types.ts`) is the page as the
  virtual module gives it: `id`, `title`, `packageName`, `packageVersion`
  and `markdown`.
- `NotebookExtensionOptions.reference` and
  `AgentSessionControllerOptions.reference` carry the pages, passed through
  `openAgent` and the controller the same way as `shellTimeoutMs`.
- `src/lib/agent-runtime.ts` imports `pages from 'virtual:reference-docs'`
  and calls `new AgentSessionController({ ...options, reference:
options.reference ?? pages })`. `App.tsx` is unchanged.

`agent-runtime` is only reached through
`import('./lib/agent-runtime')`, so the Markdown lands in an `agent-*`
chunk (or a chunk shared with `reference.html`), not the main page's
start-up graph. `npm run check:agent-reference` guards that.

`reference_read` (`packages/agent/src/reference-tool.ts`) is registered
next to `skill_read`: `replay: 'safe'`, not in `RUNS_CODE`, and
`scopeForTool` already returns `undefined` for it. It asks for no
approval.

### Parsing and matching

Parsing is exported pure functions over the Markdown: `##` and `###`
headings outside ``` / ~~~ fences are entries, each section running to the
next heading of its level or higher, or the page's end. An entry's name
drops backticks, a trailing `{#anchor}` and closing hashes. The intro is
everything before the first entry, without leading comments or the `#`
title.

Matching is exact, then case-insensitive, then case-insensitive prefix.
An entry matches as its name with and without its argument list
(`jupyter.table(value, options?)` → `jupyter.table`) and with and without a
leading `jupyter.` / `device.`, so `table` finds `jupyter.table` at the
exact tier and doesn't collide with `TableOptions` (a prefix-only match,
one tier down). A query with arguments still matches its signature. The
winning tier decides; several matches at it fail with the names, and no
match fails with up to five names containing the query (or the first ten
entries).

Results go through `output.ts`'s `clip`. A clipped page answer adds
`Read single entries with reference_read(page, entry).` so the agent
knows to narrow, and a clipped index clips the page blocks but keeps its
closing line, so the instruction survives on the full bundle.

### The bundle check

`scripts/check-agent-reference.mjs` (`npm run check:agent-reference`, run
in CI's build job right after `npm run build`) reads `dist/index.html`,
takes every `<script src>` and `<link rel="modulepreload">`, follows their
static `import ... from "./x.js"` / `import "./x.js"` statements
transitively (not `import(...)`), and fails if any reachable module
contains a marker heading from the package's jupyter reference
(`jupyter.broadcast(msgType, content, options?)`, read from
`node_modules/@tlockney/cdp-kernel/docs/jupyter-reference.md` so it
follows the package). It also fails when no `dist/assets/*.js` contains
the marker at all, which would mean the build dropped the pages. It
prints the start-up files and the number of asset files that carry the
marker.

On this build: 21 start-up scripts / 21 modules in their static graph;
the marker is in 1 of 199 `dist/assets/*.js` files, and in none of the
start-up modules.

### Tests

- `packages/agent/src/reference-tool.test.ts`: parsing (entries, levels,
  fence, end of page, intro), the index with ids and versions, a page's
  intro and indented `###` entries, exact / case-insensitive / prefix and
  short-name matches, ambiguity, unknown entry with close matches and
  with no matches, unknown page, entry without a page on one and on two
  pages, clipping with the note, no pages, no approval, `RUNS_CODE`, and
  the preamble only when pages are present. One test reads the real
  bundled jupyter page from `node_modules` and reads `table` through it.
- `src/lib/agent-runtime.test.ts`: `createAgentSession` passes the
  bundled pages when the caller gives none, and keeps the ones it gives.
- `apple/Tests/GanymedeTests/AgentInspectorTests.swift`: `reference_read`
  shows **Read reference**, beside `data_query`'s case.

### Commands

- `npm run check` — passed.
- `npm test` — passed, 173 files, 3091 tests.
- `npm run build` — passed.
- `node scripts/check-agent-reference.mjs` — passed (output above).
- `node scripts/check-agent-skills.mjs` — passed; the journal copy still
  matches `c876760b0661f402d2f61583304666d14e46997f`.

### Not done

The Apple label and its test weren't run: this run had no `xcodebuild`
(the brief's commands are the web build's), so `AgentInspectorTests`
waits for CI's macOS job.

### By hand (#399)

On the Mac, ask the agent which options `jupyter.table` takes: it calls
**Read reference** without an approval card and answers from the entry.
