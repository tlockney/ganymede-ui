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
(Cell, see below).

`PaletteContext` gains `hasSession`, `otherSessions`, `agentAvailable` and
`agentRunning`, filled where `App.tsx` builds it. No new page commands, and
none of these ids is in the shortcuts table, so none is listed twice.

Follow-up commits in the same change. Go to Cell… asks for a cell number
counted from 1 and runs a new `go-to-cell-number` command, which parses the
text, quietly does nothing for anything but an integer from 1 to the cell
count, and calls `go-to-cell` with n-1; `go-to-cell` itself is unchanged.
Search Files… (File) runs a new `search-files` command: it opens the page's
sidebar, shows its file search (the Search tab on a machine) and focuses the
field, through a `searchFocus` counter prop on `Sidebar`. The palette lists it
only when the page draws its own sidebar (`!native`), and dims it without a
connection; the apps' Find navigator tab is ui#1193.
