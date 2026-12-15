## 2026-12-15, iPad tab commands follow the focused scene (#1164)

`IPadTabCommands` (`FocusedModels.swift`) has the same shape as `APIReferenceAction`, which left Help › API Reference stuck disabled until it conformed to `Equatable` (#1159): a struct of closures with no `==`, published with `.focusedSceneValue`. It feeds New Tab, Close Tab, New Console and the tab-switching items on the iPad's menu bar.

There was no simulator to probe whether those items go stale (XCUITest can't reach the iPadOS menu bar anyway, see the #1159 entry), so this treats them as at risk and fixes them the same way, rather than waiting for a report.

`IPadTabCommands` now has an `id`, the scene's `windowID`, and conforms to `Equatable` by that `id` plus every field the menu items' `.disabled(...)` reads in `IPadChrome.swift`: `canClose`, `canCycle` and `canCreateConsole`. The closures are left out, as they can't be compared. Commands from one scene with the same state are equal, so a body pass's fresh closures are no change. A change of scene or of that state makes them unequal, so the items refresh and never keep an old enabled or disabled state.

`APIReferenceTests.testIPadTabCommandsEqualityFollowsSceneAndState` covers equal for the same scene and state, and unequal for a different scene id or any one state field.

`IOSCloseTabKeyUITests` already opens a second tab with ⌘T and closes it with ⌘W (and checks ⌘W on the lone start tab does nothing), which exercises the Close Tab state through the real menu commands, so it is not extended.

Not checked: the focus change between two windows in Stage Manager, by hand. Add to the #273 line: with two windows, ⌘T and ⌘W act on the focused one, and Select Next Tab is enabled only in a window with two or more tabs.
