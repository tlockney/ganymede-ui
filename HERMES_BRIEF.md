# Brief: `reference_read` for the built-in agent (tlockney/ganymede-ui#1158)

Repo tlockney/ganymede-ui, branch `claude/project-thread-d62fy2` (from `main` at f30f975; #1157 is merged). Implement the whole issue; commit early and often (the run has a turn cap, and uncommitted work is lost to the next run). Don't launch apps, take screenshots, run `defaults`, or change appearance. Read issues #1158 and #1148 with `gh` if you can; this brief is complete without them. Delete `HERMES_BRIEF.md` in your commit if it is in the tree.

## Goal

The built-in agent (`packages/agent`) can read the full cell API reference the app already bundles for Help > API Reference (`virtual:reference-docs`, built by `scripts/reference-docs.ts`): the `jupyter` page, the widgets and comms page, and the `device` page, at the exact package versions the app ships, offline. Read-only, no approval (like `skill_read`).

## Agent side (`packages/agent/src/reference-tool.ts`, registered next to `skill_read`)

Types (in `packages/agent/src/types.ts`):

```ts
/** One bundled API reference page (#1158), as `virtual:reference-docs` gives it. */
export interface ReferencePage {
  id: string;            // 'jupyter' | 'widgets' | 'device' today
  title: string;
  packageName: string;
  packageVersion: string;
  markdown: string;
}
```

The pages reach the agent through options, so `packages/agent` never imports the virtual module: add `reference?: readonly ReferencePage[]` to `NotebookExtensionOptions` (tools.ts) and to `AgentSessionControllerOptions` (controller.ts), passed through where `shellTimeoutMs` is (see `index.ts` `openAgent` too).

Parsing (pure functions, exported for tests): an entry is a `##` or `###` heading outside fenced code blocks (``` and ~~~). Its name is the heading text with backticks and trailing `{#anchor}` removed, trimmed. Its section runs from its heading to the next heading of the same or higher level (`#`, `##`, or `###` for a `###` entry), or the end of the page. The page intro is everything before the first entry heading (skip the `#` title line if it is the first line).

Tool `reference_read`:

- parameters `obj({ page: opt(str()), entry: opt(str()) })`; `replay: 'safe'`; not in `RUNS_CODE`; `scopeForTool` returns `undefined` (copy the data_query / skill_read no-approval test).
- description: "Read the bundled API reference for what notebook cells can call: the `jupyter` helpers (display, table, sql, chart, widget, params, result, host, prompt, ...), widgets and comms, and `device`, matching the versions this app ships. No arguments lists the pages and their entries; `page` gives a page's intro and entry list; `page` and `entry` give one entry in full. Look an entry up before using a helper you aren't sure of."
- No pages (option missing or empty) → `fail('The API reference is not bundled in this build.')`.
- No arguments → one block per page: `<id>: <title> (<packageName> <packageVersion>)` then its entry names, comma-separated on one line (`##` entries; put each `###` entry under its `##` as `parent > child` only if that stays short; otherwise list all names flat). End with `Read an entry with reference_read(page, entry).`
- `entry` without `page` → search all pages; if exactly one page has the match, use it; if several, fail listing `page: entry` pairs.
- `page` unknown → `fail('No reference page "<page>". Pages: jupyter, widgets, device.')` (the real ids).
- `page` only → the intro, then `Entries:` and the entry names, one per line, `###` indented two spaces.
- `page` + `entry` → that section in full. Matching on the name (and also on the name with a leading `jupyter.` / `device.` stripped, so `table` finds `jupyter.table`): exact first, then case-insensitive, then case-insensitive prefix. Several matches at the winning tier → `fail('"<entry>" matches several entries: <names>. Pass one of them.')`. None → `fail('No entry "<entry>" on <page>. Close matches: <up to 5 names containing the text, case-insensitive>')` (or `Entries: <first 10>` when nothing contains it).
- All text output goes through the same `clip` the other tools use; when a page-only answer is clipped, add `Read single entries with reference_read(page, entry).`

Preamble: after `skillIndex()`, one line when pages are present: `API reference: reference_read has the full jupyter, widgets and device APIs (pages: <ids>).`

## App side

`src/lib/agent-runtime.ts` imports `pages from 'virtual:reference-docs'` and passes `reference: options.reference ?? pages` into `AgentSessionController`. Nothing in `App.tsx` changes beyond what the type needs. This keeps the Markdown out of the main page's start-up chunks: `agent-runtime` is only reached through `import('./lib/agent-runtime')`. The reference page (`reference.html`) imports the same module, so the Markdown may also sit in a chunk shared with it; that is fine.

Build check `scripts/check-agent-reference.mjs`, run after `npm run build` (add it to `package.json` as `check:agent-reference` and to the CI build job right after the build step in `.github/workflows/ci.yml`; read the job first): read `dist/index.html`, collect every JS file it loads with `<script src>` or `<link rel="modulepreload">`, follow their static `import ... from "./x.js"` / `import "./x.js"` statements transitively (not `import(...)`), and fail if any of them contains a marker string from the bundled jupyter reference (pick a heading text unique to `docs/jupyter-reference.md` and read it from `node_modules/@tlockney/cdp-kernel/docs/jupyter-reference.md` so the check follows the package). Also fail if no `dist/assets/*.js` contains the marker at all. Print what it checked.

## Labels and skills

- `src/components/AgentPanel.tsx` `toolLabel`: `reference_read` → `Read reference`. `apple/Sources/Ganymede/AgentInspector.swift` `displayName`: the same, with a test in `AgentInspectorTests.swift` next to `data_query`'s.
- `packages/agent/skills/typescript-notebooks/SKILL.md`: one sentence where it lists helpers: this guide covers the common helpers; for any other helper or option, read its entry with `reference_read` (for example `reference_read('jupyter', 'jupyter.table')`) before using it. `skills/README.md`'s tool list gains `reference_read`. `skills.test.ts` already checks named tools exist. Don't touch the journal skill or `UPSTREAM.json`.
- Policy: if `packages/agent/src/policy.ts` has a per-tool table or a test listing read tools, add `reference_read` there as a read tool with no scope.
- `docs/apps.md`: in the existing `**Unreleased.**` Agent note, one sentence: the agent can read the bundled `jupyter`, widgets and `device` API reference, the same pages as Help > API Reference, with no approval.

## Tests

Agent (`packages/agent/src/reference-tool.test.ts`, small hand-written pages, plus one test on the real bundled jupyter page if `packages/agent` tests can read `node_modules/@tlockney/cdp-kernel/docs/jupyter-reference.md` with `fs`): index (ids, versions, entries), page only (intro + entries, `###` indented), entry exact, case-insensitive, prefix, `table` finding `jupyter.table`, ambiguous, unknown with close matches, unknown page, entry without page (one match, several), a `##` heading inside a fenced block ignored, an entry at the end of a page, a `###` entry ending at the next `##`, clipping of a huge page with the note, no pages → the fail message, no approval asked, not in `RUNS_CODE`, preamble line present only with pages.

App: `src/lib/agent-runtime` test (or extend an existing one) that `createAgentSession` passes the bundled pages when none are given. Build check: run it after your local build and say the output in the dev log.

## Docs

Dev log `docs/notes/<date you commit>-agent-reference-read.md`, heading `## <date>, Agent: reference_read (#1158)`: why (skill is a guide, not the API), how pages reach the agent (options, not the virtual module), matching rules, the bundle check and why, tests, commands, "Not done" if any, and a "By hand (#399)" line: on the Mac, ask the agent which options `jupyter.table` takes; it calls **Read reference** without an approval card and answers from the entry.

## Commands (run all)

```sh
npm ci && npm run check && npm test && npm run build && node scripts/check-agent-reference.mjs && node scripts/check-agent-skills.mjs
```

`npm run check` includes lint and `prettier --check .`: run `npx prettier --write` on every file you add or change before committing. Don't run `npm run e2e`.

Commit with a message starting `Agent: reference_read for the bundled API reference (#1158)` and a body ending `Closes #1158`.
