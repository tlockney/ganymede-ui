## 2026-11-29, iPad inspector and Mac inspector polish for #249 (#276)

Brought the Outline & Variables inspector to iPad and completed the Mac inspector
polish items under #245.

### What changed

- **Shared `VariablesInspector` (`apple/Sources/Ganymede/VariablesInspector.swift`,
  `Inspector.swift`, `apple/project.yml`):** Extracted `VariablesInspector` and
  `VariableRow` out of macOS-only `Inspector.swift` into a cross-platform SwiftUI
  view with touch-comfortable 44pt targets and expandable-row taps on iOS while
  keeping the compact desktop layout on macOS. Added `VariablesInspector.swift`
  to both `GanymedeTests` and `GanymedeTests-iOS`.
- **iPad Inspector & 3-area fill layout (`apple/Sources/Ganymede/IPadInspector.swift`,
  `Touch/IPadLayout.swift`, `Touch/IPadToolbar.swift`, `IPadChrome.swift`,
  `FocusedModels.swift`, `ContentView.swift`):**
  - Added `IPadInspector` (resizable trailing column in wide landscape, full-screen
    when filling) and `IPadInspectorSheet` (`.medium`/`.large` sheet with drag
    indicator in portrait or narrow Split View `< 600pt`).
  - Generalized iPad's `mainFills`/`panelFills` booleans onto shared
    `WindowLayout`/`WindowArea` (`.notebook`, `.panel`, `.inspector`) so any of
    the three areas can fill the screen and auto-restore when toggled off or
    navigating away from a notebook.
  - Added the `sidebar.right` Inspector toggle (`inspector-toggle`) to
    `IPadRedesignedToolbar` (full width and compact Split View when a notebook is
    open), `Show/Hide Inspector` (`⌥⌘0`) to `IPadCommands` via cross-platform
    `\.inspectorController`, per-scene `@SceneStorage` persistence, and
    `VariablesInspectionTracker` for `inspect-variables` on/off and reload re-sync.
- **Command Palette `toggle-variables` native routing (`src/lib/native.ts`,
  `src/App.tsx`, `WebView.swift`, `Tabs/WorkspaceTabHost.swift`,
  `ContentView.swift`, `InspectorController.swift`):** Added `showNativeInspector`
  posting to `webkit.messageHandlers.inspector` on Mac and iPad (leaving browser
  and iPhone unchanged), toggling the native inspector on `.variables` instead of
  opening a duplicate web `VariablesPanel`.
- **Mac Inspector polish (`ContentView.swift`, `WindowLayout.swift`,
  `Inspector.swift`, `NavigatorSidebar.swift`):**
  - Stopped polling variables whenever the inspector is folded under a filled
    notebook or panel (`InspectorController.wantsVariables(showsNotebook:in:)`).
  - Added `InspectorFocus` / `inspectorHasKeyboard(in:)` so `⇧⌘↩` fills the
    window with `.inspector` when keyboard focus sits inside the inspector.
  - Added accessible current-section highlighting (`PageState.currentHeadingIndex`)
    to Mac `OutlineNavigator`, matching iPad and iPhone.
  - Mirrored inspector persistence under `UITestHarness.isActive` so Mac XCUITest
    verifies shown/Variables-tab persistence across relaunch.
- **Tests & docs (`src/lib/native.test.ts`, `src/App.test.tsx`,
  `InspectorControllerTests.swift`, `IPadChromeTests.swift`,
  `WindowLayoutTests.swift`, `WorkspaceTabStoreTests.swift`,
  `SidebarStyleTests.swift`, `IOSWorkspaceUITests.swift`,
  `MacPanelAndInspectorUITests.swift`, `docs/apps.md`):** Added Vitest, Swift
  unit, and Mac/iPad XCUITest coverage and documented iPad Inspector as
  unreleased in `docs/apps.md`.
