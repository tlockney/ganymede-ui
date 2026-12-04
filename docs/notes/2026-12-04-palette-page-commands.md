## 2026-12-04, Palette page commands it left out (#1168)

Goal: list in the palette the page commands that menus and buttons already
run, dimmed under the same conditions.

Added to `paletteEntries`, each on its existing page id: `restart-run-all`
(Kernel, needs `editCells`), `shutdown-kernel` (Kernel, by the open notebook's
path, needs a running session), `shutdown-others` (Kernel, needs other
sessions, as the iPad menu's `!otherSessions.isEmpty`), `close` (File, needs a
notebook), `refresh-kernels` (Kernel, needs a connection), `clear-recents`
(File, only with recents), `agent-stop` (Agent, only while the agent runs),
`agent-reset` (Agent, needs the agent on and a notebook) and `go-to-cell`
(Cell, prompts for the index; the command counts from 0).

`PaletteContext` gains `hasSession`, `otherSessions`, `agentAvailable` and
`agentRunning`, filled where `App.tsx` builds it. No new page commands, and
none of these ids is in the shortcuts table, so none is listed twice.

Left out: Search Files…. The page's `search` command takes the apps'
JSON request and only feeds the apps' own sidebar; the browser sidebar's
Search field is local state with no page command to open it. A palette entry
needs a new command to focus that field, which is its own change.
