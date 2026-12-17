## 2026-12-17, iPad Close Tab holds ⌘W after a first launch (#1456)

The iPad's File › Close Tab was built from the scene's `iPadTabCommands`
focused value, and left out of the menu while that value was nil. After a
first launch it can stay nil in the menus while the window is key (#1348).
Close Tab's key is then ⌘W, so `UserMenuKeys.closeKeyIsFree` is false and
`iPadRoot` adds no hidden ⌘W guard (#1242): nothing held ⌘W, and the system's
Close Window took it and ended the app. #1444 named this under "Not done".

What changed, as #1444 did for the Zen toggles:

- `KeySceneProbeView` holds the scene's `IPadTabCommands`, which
  `iPadZenRoot` passes to `KeySceneProbe`, and `KeyScene.tabCommands(focused:)`
  returns the focused value, else the key scene's.
- On the iPad, New Tab and Close Tab are always in the File menu
  (`IPadTabMenu.shown`; the iPhone has no tabs and keeps them out). Pressed,
  they ask `KeyScene.tabCommands`, and with none do nothing. Close Tab is
  still never disabled (#1241), so it always holds ⌘W. The hidden ⌘W guard
  and `closeKeyIsFree` are as they were: they still cover Close Tab moved to
  another key.
- Select Next/Previous Tab are never disabled on the iPad either, since the
  menu isn't rebuilt on every focused-value change and a disabled item could
  stay disabled (#1444). They cycle only when the resolved commands say
  `canCycle`. Off the iPad they are disabled without a focused value, as
  before.
- New Notebook and New DuckDB Console use the resolved tab commands when
  pressed, and still fall back to the page when there are none. The console
  runs only when `canCreateConsole` is true, as its disabled state said for
  a focused value.
- `--uitest-no-focused-menu-values` now withholds the tab commands too (the
  focused value is nil in `iPadRoot`; the probe still has them), so the
  fallbacks run on every launch.

Tests: unit tests for `IPadTabMenu.shown` (`IPadTabMenuTests`, iPad and
other devices, with and without the value). UI tests on the iPad simulator,
which run on the CI simulator (the macOS runners), not where this was
written: `IOSCloseTabKeyUITests.testIPadCommandWClosesTabsWithoutFocusedMenuValues`
(⌘T, then ⌘W closes the second tab and keeps the app, and ⌘W on the lone
blank tab keeps it too; skipped when the simulator never takes ⌘T, #1218) and
`IOSMenuUITests.testIPadFileMenuShowsCloseTabRightAfterLaunch` (File › Close
Tab's label from the menu bar ends with `, w`). These were not run when
written.
