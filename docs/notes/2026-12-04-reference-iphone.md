## 2026-12-04, API Reference on iPhone (#1185)

Step 3b of #1160: the iPhone's reference is pushed screens in the main
navigation stack, not the Settings sheet. The index is a screen from the
main list, and a page is a screen from the index, with the system back
button. Nothing of the reference is read in the list or in Settings, as the
#1160 rule says.

### What changed

`PhoneScreen` moved from `ContentView` to `Touch/PhoneChromeState.swift` so
the unit tests, which compile that UIKit-free helper file, can name it. It
gained `.referenceIndex` and `.reference(page: String?, anchor: String?)`;
`ContentView`'s `navigationDestination` shows `ReferenceNavigator` for the
index and `APIReferenceView(url: APIReferenceResources.pageURL(page:anchor:),
token:)` for a page, both titled "API Reference" with the inline display.
`referenceRequest` bumps on every pick and entry so the same page picked
twice still reloads.

The first screen's Help section has an API Reference row (`phone-api-reference`)
that appends `.referenceIndex`. Help › API Reference (the scene's focused
value) and Settings › Help › API Reference (`SettingsScreen.openReference`,
now a required closure) call `openReferenceOnPhone()`: Settings closes, then
`phonePathAfterOpeningReference(_:)` appends `.reference(nil, nil)` unless the
top is already a reference, so Help while a page shows keeps that page.

The old sheet is gone: `iOSAPIReferenceSheet`, `showAPIReferenceSheet`,
`sheetState.apiReference`, and `IOSSheetCoordinator`'s `apiReference`,
`pendingAPIReference`, `dismissAPIReference`, `requestAPIReference`,
`apiReferenceDismissed` and `.apiReference` picker target. The coordinator
keeps `.cover`, `.settings` and `.root`. The iPad's Reference tab and its
`openReference(page:anchor:)` path are unchanged.

`phonePath` is `@State`, not saved or decoded, so an older or newer build
has no stored path to migrate; the new cases need no lenient decode.

### Tests

- `APIReferenceTests.testPhoneReferencePushAppendsOnceAndKeepsATopReference`
  covers the push rule: an empty and a notebook path gain
  `.reference(nil, nil)`, and a path topped by a page is returned unchanged.
- `IOSReferenceTabUITests.testThePhoneReferenceIndexPushesAPageAndBackReturns`
  drives the iPhone: the list's API Reference row, filter "table", pick
  `jupyter.table`, the page (title "API Reference"), then Back to the index.

### Checks

All on this branch, at the final source state, with
`-skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO`.

- `xcodebuild -project Ganymede.xcodeproj -scheme Ganymede-iOS -configuration
  Debug -destination 'platform=iOS Simulator,name=iPhone 17'
  -derivedDataPath build/DerivedData build`: **BUILD SUCCEEDED** (and again on
  the iPhone 17 (API Reference) device after the last comment-only edit).
- `xcodebuild -project Ganymede.xcodeproj -scheme Ganymede -configuration
  Debug -destination 'platform=macOS' -derivedDataPath build/DerivedData-mac
  build`: **BUILD SUCCEEDED**.
- iPhone 17 (API Reference) simulator, `test -only-testing:
  GanymedeTests-iOS/APIReferenceTests -only-testing:
  GanymedeTests-iOS/NavigatorTabTests`: 38 tests, 0 failures; the new test
  passed in 0.023 s.
- iPhone 17 (API Reference) simulator, scheme `GanymedeUITests-iOS`,
  `-only-testing:GanymedeUITests-iOS/IOSReferenceTabUITests/
  testThePhoneReferenceIndexPushesAPageAndBackReturns`: passed in 30.9 s.
  Rerun on the iPhone 17 Pro Max (API Reference) simulator for the 6.9-inch
  screenshots: passed in 33.5 s. The final source state, on the Pro Max:
  passed in 24.6 s.

The existing iPhone 17 simulator couldn't install (permission denied in
its data folder), so the run used devices created for this run; the app is
the Debug build from `build/DerivedData`.

### By-hand checks

Screenshots are in the run's `shots/` folder, taken on the iPhone 17 Pro Max
simulator (6.9-inch, 1320×2868). Light and dark came from the app's
`--uitest-appearance` launch argument with `-AppleInterfaceStyle` passed as
a launch argument; system appearance was not changed.

- The first screen in light, its Help section holding the API Reference row
  beside Add Folder: pass (`01-main-list-api-reference-light.png`).
- The pushed index in light, "table" in the filter and `jupyter.table` as
  its one result: pass (`02-index-table-light.png`).
- The pushed `jupyter.table` page in dark, the back chevron, no Done: pass
  (`03-reference-page-dark.png`).
- Settings › Help › API Reference in light: Settings closed, the reference
  screen shown at its first page: pass
  (`04-settings-help-reference-light.png`).

Help › API Reference from the menu with a keyboard is not exercised by the
UI test; it reaches the same `openReferenceOnPhone()` path as Settings ›
Help, which shot 04 covers.
