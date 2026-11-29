## 2026-11-29, iPad and iPhone App Intents (#1002)

`NotebookIntents.swift` was previously gated behind `#if os(macOS)` so
none of Ganymede's notebook Shortcuts actions (`OpenNotebookIntent`,
`NewNotebookIntent`, `RunNotebookIntent`,
`RunNotebookWithParametersIntent`, `RunCellIntent`,
`ReadOutputsIntent`, `KernelControlIntent`, `ListNotebooksIntent`,
`NotebookEntity`, `NotebookQuery`, `GanymedeShortcuts`) existed on iPad
or iPhone.

Removing the outer `#if os(macOS)` gate and isolating only the platform
hooks inside `IntentServer.Environment` brought all eight actions and
`GanymedeShortcuts` to iPad and iPhone while keeping macOS behavior
unchanged:

- **Discovery and security-scoped access.** `NotebookFinder` now walks
  multiple deduplicated roots on iOS (the currently open
  `serverRootFolder`, the app's `Documents` folder, and granted
  `LinkFolderStore` bookmarks via `LinkFolderStore.acquireAccess()` /
  `ScopedAccess`, kept open across the async walk and released in
  `defer`). `RecentNotebookStore` persists local iOS recents from
  `SpotlightSettings.sync(recents:)` in `UserDefaults` so Shortcuts can
  suggest recently opened notebooks even on a cold launch before any
  `WKWebView` loads.
- **Server-root containment and opening.** `NotebookActions.apiPath`
  delegates non-`/` roots to `LinkFolders.relativePath`, rejecting `..`
  traversals, sibling prefix collisions, and escaping symlinks before
  hitting the server. `OpenNotebookIntent` and `NewNotebookIntent`
  enqueue opens on `AppModel.pendingIntentOpens`, which `ContentView`
  routes through `LinkOpener.openIntent(...)` (handling immediate open,
  cold-launch parking until `pageReady`, switching back to `Documents`,
  and granted-folder switches). `AppModel.readyServer()` probes
  `resume()` on iOS so a loopback socket closed during suspension is
  restarted automatically.
- **Foreground vs remote execution and permissions.** Using iOS/macOS 26
  `supportedModes: IntentModes` (replacing deprecated `openAppWhenRun`),
  run and kernel-control intents declare
  `[.background, .foreground(.dynamic)]` on iOS: `IntentExecutionPolicy`
  transitions to the foreground via `continueInForeground` when running
  on-device (or targeting `cdp-browser`) because iOS kills in-app WebKit
  kernels ~30 s after suspension, and runs in the background when a
  remote kernel server is configured. First-run confirmation on iOS uses
  AppIntents' `requestChoice` (**Run Once**, **Always Allow**,
  **Cancel**) backed by `URLRunPermissions` with `#584` file-stamp
  protection, exposed for review and revocation under Settings ›
  Shortcuts Permissions.
