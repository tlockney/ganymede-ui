## 2026-11-29, Notebook widgets follow-ups (#494)

Implemented the four actionable code follow-ups from #494 while leaving the two
open design questions (whether `device.widget.update` should resolve as a no-op
while off, and whether toggling the switch off clears published widgets) for
decision on #494:

- **Lock screen accessory families**: Added `.accessoryRectangular` and
  `.accessoryInline` to `NotebookWidget` on iOS (Apple marks both
  `@available(macOS, unavailable)` in WidgetKit's macOS SDK). Added pure
  platform-independent formatting helpers in `WidgetState` (`Presentation`,
  `rectangular(for:)`, `inlineText(for:)`, `message(for:)`, `inlineSummary`) so
  macOS unit tests cover every family and state.
- **`.off` widget links to Settings › Device**: Added a strictly validated
  `ganymede://settings[?tab=<tab>]` route in `AppURL` (case-insensitive
  allowlist of non-developer `SettingsTab` values, rejecting unknown tabs,
  duplicate/unexpected query parameters, and extra path components). Routed it
  on macOS through `AppURLHandler` + `SettingsOpener` (with a cold-launch
  `SettingsOpenCoordinator` queue until SwiftUI registers `openSettings`) and
  on iOS through `LinkOpener` + `ContentView` (`SettingsTab.iosPath(for:)` now
  also handles `.device`). `WidgetState.off.url` now returns
  `ganymede://settings?tab=device`.
- **Deleted notebook cleanup & rename following**: Added `remove(notebook:)`,
  `move(from:to:)`, and `pruneMissing(fileExists:)` to `PublishedWidgets` and
  `UserDefaultsWidgetStore` with strict `/` folder boundary matching and
  `stat()`-based `ENOENT`/`ENOTDIR` pruning (avoiding false drops on iOS
  security-scoped folders returning `EPERM`/`EACCES`), skipping redundant
  WidgetKit reloads when nothing changed. Wired `WidgetCleanup` into
  `LocalFileSource` (covering macOS, iPad, and iPhone sidebar trash/delete and
  rename), `KernelHost` + `AppKernels` (`kernelRelay` `moved` now includes
  `publishedWidgetNotebooks`, and `deleted` handles page-driven deletes),
  `WidgetSettings`, and app foreground/launch pruning.
- **Opt-in headless background refresh**: Added `WidgetNotebooks` App Group
  copy store (`AppGroup.container()/Widgets/`), managed in `WidgetSettings`
  alongside `ShareSheetSettings`. Shared `ScriptRunner.swift` and `build/runner`
  into `GanymedeWidgets` and `GanymedeWidgets-iOS` with matching entitlements
  and Info.plist usage descriptions. Added `SelectPublishedWidget` parameters
  `refreshInBackground` (off by default) and `refreshInterval`, backed by a
  testable `WidgetRefresher.resolveTimeline` with a 10s time budget, "always
  only" permission ledger, and `UserDefaultsWidgetStore(..., reloadsTimelines:
false)` so a timeline refresh never triggers a recursive WidgetKit reload.

What this taught us:

- `WidgetFamily.accessoryRectangular` and `.accessoryInline` are marked
  `@available(macOS, unavailable)` in the macOS SDK, so they must stay gated
  behind `#if os(iOS)` in `NotebookWidget.swift` while keeping formatting logic
  platform-independent in `WidgetState.swift`.
- Running `device.widget.update` inside a WidgetKit `timeline(for:in:)` call
  must suppress `WidgetCenter.shared.reloadTimelines` (`reloadsTimelines:
false`) to prevent a recursive reload loop that would exhaust WidgetKit's
  reload budget.
- On macOS, tapping a widget on cold launch delivers `kAEGetURL` before SwiftUI
  mounts its first window and populates `@Environment(\.openSettings)`; queuing
  the requested `SettingsTab` in `SettingsOpenCoordinator` until
  `OpenSettingsReader.onAppear` ensures cold-launch Settings links still open
  directly to the target tab.
