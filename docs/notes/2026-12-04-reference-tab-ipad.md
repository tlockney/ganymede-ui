## 2026-12-04, API Reference tab on iPad (#1160)

Step 3a of #1160: the reference is read in a tab of the iPad's main tab
strip, beside the notebooks, and the sidebar shows only its index. The
iPhone keeps the Settings sheet and the menu bar's sheet; that is the next
step.

### What changed

`NavigatorTab.reference` is the iPad capsule's sixth and last tab (`⌘7`),
on this device and on a connected machine, with the Mac's title, symbol and
help text. `ReferenceNavigator` is now cross-platform: the Mac draws it in
its sidebar, the iPad in place of the sidebar's `List` (`IPadChrome.referencePane`,
under the brand header and capsule), since a `List` can't hold another. Its
filter stays `@SceneStorage("navigator.referenceQuery")` on both.

Picking a page or an entry opens the reference in a tab of the main view.
`IPadTabStore.openReference(page:anchor:)` reuses the scene's one reference
tab, retargeting it and bumping its request token when the pick names a page
or anchor, and leaving its page alone for Help (`nil`, `nil`). The tab is
`IPadReferenceTabState`, with its place, page, anchor, request token and
restoration key; `IPadTabHost` hosts `APIReferenceView(url:token:)` for it.
Help and Settings › Help open or select the tab; the Settings entry point
uses the new `openReference` closure on `SettingsScreen`.

Descriptors, save/restore and the lenient per-tab decode cover the new tab,
so a saved set with one restores it and an unknown tab kind is skipped
rather than losing the set. `IPadTabStoreTests` covers open, retarget,
select-only, save/restore and the one-per-scene rule; `NavigatorTabTests`
covers the iPad tab arrays and the reference tab's metadata;
`IOSReferenceTabUITests` covers the index, picking an entry and retargeting.

### Tests

- `xcodebuild build` for macOS: pass.
- `xcodebuild build` for Ganymede-iOS on the iPad Pro 11-inch (M5)
  simulator: pass.
- iPad simulator, `GanymedeTests-iOS`: `IPadTabStoreTests`,
  `NavigatorTabTests` and `ReferenceIndexTests` — 62 tests, 0 failures.
- macOS, `GanymedeTests`: `NavigatorTabTests` and
  `WorkspaceTabStoreTests` — 50 tests, 0 failures.
- `IOSReferenceTabUITests` on the iPad simulator: 1 test, pass (24.0 s).
  It is part of the `GanymedeUITests-iOS` target, and the `UI Tests`
  workflow (`apple/scripts/run-uitests.sh ios`, iPad included) runs that
  scheme nightly and on demand; it does not run on pull requests.

### By-hand checks

Screenshots are in the run's `shots/` folder; light and dark came from the
app's `--uitest-appearance` launch argument, never system settings.

- The sidebar's Reference tab with filter "table" lists only the matching
  entry: pass (`01-sidebar-reference-filter-table-light.png`).
- Picking `jupyter.display` opens the reference in a main-view tab beside
  the `guide` notebook tab, scrolled to the entry, index still in the
  sidebar: pass (`02-reference-tab-beside-notebook-light.png`).
- The same in dark: pass (`03-reference-tab-beside-notebook-dark.png`).
- Settings › Help › API Reference (opened from the iPad toolbar's More
  menu) closes Settings, selects the scene's reference tab and opens it at
  the reference's first page: pass
  (`04-settings-help-opens-reference-tab-light.png`).
- `IPadChrome.referencePane` shows only the index — `ReferenceNavigator`'s
  filter and page/entry list under the sidebar's header — and nothing of
  the reference's content, which is the main view tab's.
- Picking a second entry retargeted the same reference tab instead of
  opening a second: pass (asserted by the UI test).

### What's left of #1160

The iPhone's reference: it still uses the Settings › Help sheet and the
menu bar's sheet; step 3b moves it to the iPhone's own presentation. Copy
and Insert into notebook for the reference's examples, with tests for
insert, follow as the last step. The browser web app's panel and tab are
#1178.
