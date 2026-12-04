## 2026-12-04, iPhone page under a reference from the list (#1210)

The iPhone's notebook page waits in `ParkedPage` while no screen shows it
(#209, #1185). That view is the folder list's `.background`, so #1208's
review asked whether pushing a reference screen over the list, which takes
the list out of the window, suspends the page and loses the notebook's
JavaScript state.

### It doesn't

`IOSReferenceTabUITests.testPhoneNotebookKeepsItsPageUnderAReferenceFromTheList`
opens `parked.ipynb`, runs a cell that bumps `globalThis.ganProbe` and logs
`gan-probe-N`, goes Back to the list, opens API Reference from the list row,
opens `jupyter.display`, comes Back twice, reopens the notebook and runs the
cell again, waiting for `gan-probe-2`. It passes on main's code (36.2 s on an
iPhone 17 simulator), so the page was neither reloaded nor lost its state.

The likely reason is the page's own configuration: `WebView.makeWebView`
sets `inactiveSchedulingPolicy = .none`, so WebKit doesn't suspend or
throttle the page while it is out of a window. A suspended page would also
keep its heap, so the test shows "not reloaded" rather than "kept running";
the policy is what keeps it running.

A first attempt moved `ParkedPage` onto the `NavigationStack` and added a
`rehost` fallback to `updateUIView`. Both are dropped: the move fixed nothing
the test could see, and the fallback needed the recorded host in a window,
which is exactly what a lost `hostContainer` doesn't have. The test stays as
a guard.

### #1209's items

- Third iOS root (`ContentView`'s `else` after pad and phone): no screen of
  that stack is a reference, so Help and Settings › Help would open nothing.
  It is unreachable in this target, whose device family is iPhone and iPad;
  the branch says so in a comment rather than routing it to the old sheet,
  which the iPhone no longer has.
- The existing `notebook → reference → Back` test now runs the cell again and
  waits for `gan-probe-2`, so it checks the page kept its JavaScript state,
  not only its output.
- `rehost`'s fallback stays open on #1209: taking a page back when
  `hostContainer` is lost needs the representable to own a container view
  that `updateUIView` can re-add the page to.

### Test notes

The run button runs the page's selected cell, and the notebook has its last,
empty cell selected when the screen comes back, so both tests step to the
first cell with the bottom bar's stepper (`phone-stepper-prev`) before
running it again.

The new test looks its row up inside `navigator-sidebar`: once a notebook
has loaded, the parked page carries the notebook's title as its
accessibility label and comes earlier in the window's tree, so an app-wide
label search found the page, not the list's row.

### Checks

On the iPhone 17 simulator, `xcodebuild ... -scheme GanymedeUITests-iOS ...
test -only-testing:GanymedeUITests-iOS/IOSReferenceTabUITests` passed 5 tests,
1 skipped (the iPad-only tab test). The whole iPhone UI suite runs in the UI
Tests workflow on the pull request's branch.
