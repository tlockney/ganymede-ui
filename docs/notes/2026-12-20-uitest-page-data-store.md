## 2026-12-20, UI tests keep their WebKit data in a store of their own (#1499)

**Cause.** Each fresh `-UITesting` launch clears the test's defaults, so the
embedded server starts on a new port, which is a new origin to WebKit. The
service worker precaches the app again for it. The page used the default
persistent `WKWebsiteDataStore`, shared with the installed app, so the Mac
that runs the UI tests collected 600+ `127.0.0.1` origin folders (~9 GB) in
`~/Library/WebKit/com.ganymede-server.Ganymede/WebsiteData/Default`.

**Design.** Under `-UITesting` only, `UITestHarness.pageDataStore()` returns
`WKWebsiteDataStore(forIdentifier:)`, made once per launch and shared by every
page, so they share the server's login cookie and storage as they do through
`.default()`. Outside `-UITesting` it returns `.default()`.

- The identifier is kept in the test's isolated defaults (`uitest.pageDataStore`).
  A fresh launch makes a new one; `--uitest-keep-state` reuses the saved one (or
  makes one if none is saved), so the page keeps local storage, cookies and the
  service worker across the relaunch.
- Identifiers are random UUIDs whose first 4 bytes are `474E5955` ("GNYU"), so
  they differ from `AppKernels.kernelStore` and anything else the app adds.
- Once per launch, right after the store is made, every marked store other
  than the current one is removed (`fetchAllDataStoreIdentifiers`,
  `remove(forIdentifier:)`; errors ignored). It runs on keep-state launches too:
  the current store is kept, and a launch after a crashed run still cleans up.
  Unmarked stores are never removed.

**Web views.** Changed: `WebViewCoordinator.makeWebView` (macOS and iOS) and
`ShortcutsPane.makeView`, which load the app's own server. Left: `HubSignInView`
(already `.nonPersistent()`), `AppKernels` (its own kernel store),
`APIReference` (loads its own `apiref` scheme handler, not the server; it
keeps the default store, as it needs no persistent data and writes no origin
per port), the QuickLook preview (a separate extension). Popups get WebKit's
configuration, which carries the store.

**Not done.** The issue's optional idea of removing old `127.0.0.1` port data
in normal use is not done here.

**Checks.** No Swift toolchain in the container, so the Swift was read, not
built. The unit tests cover the identifier decisions and a source scan of the two
sites. `run-uitests.sh` counts the `127.0.0.1` origins in the app's default
`WebsiteData/Default` before and after the macOS XCUITests and fails the run
when the count grows, so the issue's "adds no folders" holds on every macOS UI
Tests run (the test runner's sandbox can't read that folder, the script can).
