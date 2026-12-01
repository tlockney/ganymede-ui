## 2026-12-01, New Notebook opens a tab and Close returns to the previous tab (#1110)

Fixed `File > New Notebook` (`⌘N`) replacing the current tab in place when a notebook, data file, or console is already open, and updated tab closing (`⌘W`) to return focus to the most recently active remaining tab instead of jumping to an arbitrary neighbor or dropping back to the start screen.

### What changed

- **Web React (`src/App.tsx`):** Updated `newNotebook` so apps with `openTab` open each new notebook in a new tab whenever the current tab already shows a notebook, data file, or console (skipping `guardClose` so dirty open notebooks stay untouched). Empty start-screen tabs are still reused in place and claimed synchronously via `openPathRef.current` so rapid concurrent `⌘N` presses route subsequent notebooks to new tabs.
- **macOS Tab Store (`apple/Sources/Ganymede/Tabs/WorkspaceTabStore.swift`):** Added MRU `selectionHistory` tracking to `WorkspaceTabController` so `detachSession(_:)` restores focus to the most recently active remaining tab (falling back to adjacent index when history is empty, such as after `restore(...)`). Added shared `WorkspaceTabController.activePlace(using:)` for page, editor, terminal, and background-server tabs.
- **macOS Tab Routing & Zero-Window `⌘N` (`apple/Sources/Ganymede/WindowTarget.swift`, `WorkspaceTabHost.swift`, `ContentView.swift`, `WorkspaceTabs.swift`, `NativeChrome.swift`):** Added `TabRequest.target(root:place:id:)` so `openTab` resolves connected-machine files as `.machineFile` (rejecting climbing paths and local-only DuckDB consoles), threaded the requesting tab's `Place` through `WorkspaceTabHost`, reused `activePlace(using:)` in `ContentView` and `openNewNotebookInWindow(serverFolder:)`, and added `newNotebookFolder` to `WorkspaceTabs.Request` / `WorkspaceTabs.open` so pressing `⌘N` with no windows open opens a window and creates a notebook on the routed folder.
- **Docs (`docs/apps.md`):** Updated `File > Close (⌘W)` and `File > New Notebook (⌘N)` descriptions to match the new tab behavior.

### What was verified

- Added React tests in `src/App.test.tsx` covering empty-tab reuse + subsequent new tabs, concurrent `new-notebook` presses, dirty open notebooks, and open data files.
- Added Swift tests in `WorkspaceTabStoreTests.swift`, `WorkspaceTabsTests.swift`, and `WindowTargetTests.swift` covering MRU close order, deduplication, empty-history fallback after restore, `activePlace(using:)`, `WorkspaceTabs.open` with `newNotebookFolder` (`alone: true` and `alone: false`), and `TabRequest.target(root:place:)`.
- Ran `npm run check`, `npm test`, `npm run build`, and macOS `GanymedeTests` (1,378+ tests passing), plus verified `Ganymede-iOS` and `GanymedeTests-iOS` compile cleanly.
