## 2026-12-04, iPhone page under a reference from the list (#1210)

The iPhone's notebook page waits in `ParkedPage` while no screen shows it
(#209, #1185). That view is the folder list's `.background`, so #1208's
review asked whether pushing a reference screen over the list, which takes
the list out of the window, suspends the page and loses the notebook's
JavaScript state.

### It doesn't

`IOSReferenceTabUITests.testPhoneNotebookKeepsItsPageUnderAReferenceFromTheList`
opens `parked.ipynb` and runs a cell that logs `gan-tick-N.` every half
second for two minutes. While it runs, the test goes Back to the list, opens
API Reference from the list row, opens `jupyter.display`, comes Back twice and
reopens the notebook, then waits for `gan-tick-200.`, which comes about 100 s
after the run started, well after the round trip. A page that stayed live
still has the run's output stream and shows it; a reloaded page shows only
what was saved and gets no new ticks.

A first version of this test counted runs in `globalThis` instead, and passed
on main. The review of it pointed out why that proves nothing about the
page: the in-app kernel runs in `AppKernels`' own hidden web view, which
outlives a notebook page's reload, so a counter in it goes on from one to two
whether or not the page was reloaded.

The reason the page keeps running is its configuration: `WebView.makeWebView`
sets `inactiveSchedulingPolicy = .none` when it is made with
`keepRunning: true`, as the iPhone's parked page is, so WebKit doesn't suspend
or throttle it while it is out of a window. (The iPad tab store's pages don't
pass `keepRunning`.)

A first attempt moved `ParkedPage` onto the `NavigationStack` and added a
`rehost` fallback to `updateUIView`. Both are dropped: the move fixed nothing
a test could see, and the fallback needed the recorded host in a window,
which is exactly what a lost `hostContainer` doesn't have. The test stays as
a guard.

### #1209's items

- Third iOS root (`ContentView`'s `else` after pad and phone): no screen of
  that stack is a reference, so Help and Settings › Help would open nothing.
  It is unreachable in this target, whose device family is iPhone and iPad;
  the branch says so in a comment rather than routing it to the old sheet,
  which the iPhone no longer has.
- The existing `notebook → reference → Back` test now runs the cell again and
  waits for `gan-probe-2`. That shows the kernel session survived, not the
  page (the kernel lives in its own web view); the page's part is the first
  run's output still showing on return without a rerun.
- `rehost`'s fallback stays open on #1209: taking a page back when
  `hostContainer` is lost needs the representable to own a container view
  that `updateUIView` can re-add the page to.

### Test notes

The run button runs the page's selected cell, and the notebook has its last,
empty cell selected when the screen comes back, so the reference-over-notebook
test steps to the first cell with the bottom bar's stepper
(`phone-stepper-prev`) before running it again.

The new test looks its row up inside `navigator-sidebar`: once a notebook
has loaded, the parked page carries the notebook's title as its
accessibility label and comes earlier in the window's tree, so an app-wide
label search found the page, not the list's row.

### Checks

The iPhone UI suite runs in the UI Tests workflow on the pull request's
branch; its run is linked on the pull request.
