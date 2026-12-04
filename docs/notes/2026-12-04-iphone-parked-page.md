## 2026-12-04, iPhone parked page stays in the window (#1210)

The iPhone's notebook page waits in `ParkedPage` while no screen shows it
(#209, #1185). That view was the folder list's `.background`, so pushing a
reference screen over the list took the list, the parking view with it, out
of the window — and WebKit may suspend a page in no window, losing the
notebook's JavaScript state.

### Before the fix

`IOSReferenceTabUITests.testPhoneNotebookKeepsItsPageUnderAReferenceFromTheList`
opens `parked.ipynb`, runs a cell that bumps `globalThis.ganProbe` and logs
`gan-probe-N`, goes Back to the list, opens API Reference from the list row,
opens `jupyter.display`, comes Back twice, reopens the notebook and runs the
cell again, waiting for `gan-probe-2`.

Run on main's code (the two sources reverted, the test kept):

```
xcodebuild -project Ganymede.xcodeproj -scheme GanymedeUITests-iOS \
  -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17 (API Reference)" \
  -derivedDataPath build/DerivedData -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO \
  test -only-testing:GanymedeUITests-iOS/IOSReferenceTabUITests/testPhoneNotebookKeepsItsPageUnderAReferenceFromTheList
```

It **passed** (36.2 s) — this path did not reproduce a suspension in the
simulator. Most likely because `WebViewStore.park()` had already moved the
page into `parking`, and `attachParkingToWindow()` had put that view in the
window's root view when the notebook screen was popped, so the list's
background going out of the window no longer decided where the page waited.
The test is therefore a guard from here on, not a reproduction of the
failure.

### The fix

`ParkedPage` and `.onAppear { phonePage.park() }` moved from the list onto
the `NavigationStack` itself, outside its screens: no screen the stack
pushes takes the stack's background out of the window, so the page keeps its
window and runs. `WebViewStore` is otherwise unchanged — `park()` still
parks a page covered by a reference at once (`park(coveredByReference:)`),
`rehost()` still takes it back on the notebook screen's `onAppear`, and
`attachParkingToWindow()` remains the fallback for a parking view that finds
itself in no window.

### #1209's items

- Third iOS root (`ContentView`'s `else` after pad and phone): no screen of
  that stack is a reference, so Help and Settings › Help would open nothing.
  It is unreachable in this target, whose device family is iPhone and iPad
  (`drawsNativeChrome` covers both idioms); the branch says so in a comment
  rather than routing it to the old sheet, which the iPhone no longer has.
- `rehost`'s fallback: `WebView` takes `covered:` —
  `phoneReferenceCoversNotebook(phonePath)` on the phone — and `updateUIView`
  now puts a page back when its view is still in `parking`, the screen is not
  covered, and the recorded host is in a window. That is the case where the
  notebook screen's `onAppear` missed the page (a lost `hostContainer`). A
  covered screen's page stays parked; without the flag the representable also
  updates during the push animation, and the page would go back under the
  reference screen and be suspended.
- The existing `notebook → reference → Back` test now runs the cell again and
  waits for `gan-probe-2`.

### Test notes

The run button runs the page's selected cell, and the notebook has its last,
empty cell selected when the screen comes back, so both tests step to the
first cell with the bottom bar's stepper (`phone-stepper-prev`) before
running it again.

Both phone tests also look their row up inside `navigator-sidebar`: once a
notebook has loaded, the parked page carries the notebook's title as its
accessibility label and comes earlier in the window's tree, so an app-wide
label search found the page, not the list's row.

### Checks

After the fix, on the simulator above:

- `xcodebuild ... -scheme Ganymede-iOS ... build` — `BUILD SUCCEEDED`.
- `xcodebuild ... -scheme Ganymede ... -destination "platform=macOS" ... build`
  — `BUILD SUCCEEDED`, after `xcodegen generate`. The first attempt failed
  with `cannot find 'MenuCommands' in scope`: the generated project in this
  worktree predated #1167, and the project file is not tracked.
- `xcodebuild ... -scheme Ganymede-iOS ... test -only-testing:GanymedeTests-iOS/APIReferenceTests`
  — 22 tests, 0 failures.
- `xcodebuild ... -scheme GanymedeUITests-iOS ... test -only-testing:GanymedeUITests-iOS/IOSReferenceTabUITests`
  — 5 tests, 1 skipped (the iPad-only tab test), 0 failures.
