## 2026-12-15, iPad reference tab: toolbar guard and pull-to-refresh tests (#1337)

- Pulled the four notebook-only toolbar guards (Trust, Notebook Access, journal picker, Keyboard Shortcuts) out of `IPadRedesignedToolbar` into the pure `IPadToolbarNotebookItems` value. No behaviour change.
- It lives in `Touch/IPadToolbarItems.swift`, listed in both unit test targets in `project.yml`, because `IPadToolbar.swift` needs the page model and the test targets don't build it.
- `IPadChromeTests` checks the items for a notebook tab, the reference tab (one named assertion per guard), compact width, trusted or no access wanted, an active editor and no notebook.
- A source scan fails when `IPadChrome.swift`'s `referencePane` or `ReferenceNavigator.swift` gets `.refreshable`, or when `.refreshable` appears anywhere in `IPadChrome.swift` but `filesList`.
- The journal picker call site keeps `if page.state.showsJournalPicker` spelled out, which `PageStateTests` scans for.
