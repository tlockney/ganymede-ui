## 2026-12-03, API Reference tab on Mac (#1160)

Step 2 of #1160: the reference read in a tab of the notebook window, with the
sidebar showing only its index. Help › API Reference and Settings › Help › API
Reference open that same tab; the dedicated reference window stays only as
Help's fallback when no notebook window is in front.

### Sidebar and tab

`NavigatorTab.reference` is the Mac sidebar's sixth and last tab (`⌥⌘7`, title
"Reference", symbol `books.vertical`); `NavigatorTab.tabs(for:on:)` leaves it
out of both iPad lists, which stay the exhaustive five and four. The tab's
panel is `ReferenceNavigator`: the bundled `reference-index.json` (`ReferenceIndex`,
step 1) as page rows with their entries under them, and a filter field at the
top. Rows are keyed on `"\(page.id)#\(entry.anchor)"`, never an entry's anchor
alone, because anchors are unique only within a page. Clicking a page or an
entry calls `WorkspaceTabController.openReference(page:anchor:)`, which appends
a `WorkspaceTabKind.reference` tab and selects it, or retargets the window's
existing reference tab instead of opening a second. The reference tab is opened
at the window's folder, like New Tab, so the tab set restores it.

The tab itself (`api-reference-view`) hosts the same offline `reference.html`
the window showed, scrolled to the requested anchor, so the page's own outline
and filter still work; the appearance follows the app's theme as before.

### Help and Settings Help

Help › API Reference resolves `@FocusedValue(\.openReferenceTab)` and, when a
notebook window is in front, opens or retargets its reference tab; `APIReferenceOpener`
(the reference's own window) is used only when there is no such window —
Settings alone, or none open. Settings › Help › API Reference goes through the
new Help section in Settings (`SettingsWindow.swift`), which Mac Settings did
not have before, and follows the same rule.

### Tests

- `WorkspaceTabStoreTests`: the case table for `openReference` — appended and
  selected with the page (or page#anchor) when there is no reference tab; page
  or anchor set and the tab selected when it is open but not selected; page or
  anchor set without changing selection when it is selected; Help
  (`openReference(nil, nil)`) appends at the window's folder when there is none,
  selects and keeps the page when it exists, and does nothing when it is
  already selected; closing it removes it with no prompt and selects the
  neighbour; saving and restoring keeps page/anchor and the selection. The
  restore row also fixed the test that didn't compile — `sidebarRoot` is a
  `URL`, so it compares against the folder URL, not its storage key.
- `NavigatorTabTests`: the Mac tab arrays (device and machine), `.reference`
  absent from both iPad arrays, present and last on the Mac, and its title,
  symbol, shortcut ("7") and help text.
- `xcodebuild test` (macOS, `WorkspaceTabStoreTests`, `NavigatorTabTests`,
  `ReferenceIndexTests`): pass. `xcodebuild build` for `Ganymede-iOS` on the
  iPad simulator: succeeds — the iPad switches gained explicit `.reference`
  arms (an `EmptyView` sidebar arm and the document-style arm in the tab strip)
  so the kind stays exhaustive without the tab appearing.

### Checks

Mac app built from this worktree and launched by full path, with
`-UITesting`, a private state folder and `moons.ipynb` open. Screenshots and
what each shows are in `runs/api-ref-1160b2/shots/README.md`: the sidebar's
Reference tab with the filter "table" in light and dark, the reference tab open
beside the notebook tab scrolled to `jupyter.table`, and Help › API Reference
reopening the tab it last showed. By hand: picking `jupyter.table` opened the
tab and scrolled to it; picking `jupyter.sql` afterwards retargeted the same
tab (still one); Help selected the open reference tab; ⌘W closed it with no
prompt and left the notebook alone.
