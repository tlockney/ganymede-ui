## 2026-12-04, Nightly UI Tests: Mac kernel popover and iPad connected machine (#1190)

Two tests still failed in the nightly UI Tests run after the iPad editor-close
fix.

**Mac, `MacWorkspaceUITests` (kernel popover).** The test waits for
`kernel-popover` after clicking the kernel pill. The popover is SwiftUI hosted
in an `NSPopover` through `NSHostingController`; on the CI runners' macOS 26 the
SwiftUI `.accessibilityIdentifier("kernel-popover")` is not published in the
popover window's accessibility tree (the xcresult of CI run 47299710653 shows
the popover's contents without the identifier). `KernelPopoverPresenter` now
takes an `accessibilityIdentifier` and sets it on the hosting view, made a
group element labeled Kernel, and `KernelPicker` passes `kernel-popover`. The SwiftUI modifier
is removed so there is one element with that identifier. A presenter unit test
checks the hosting view carries it. macOS 27 on the mini passed before and
after, so the CI run is the check for this one.

**iPad, `IOSConnectedMachineUITests` (links notebook).** The test looked up
`app.webViews.firstMatch` for the notebook's links. With iPad tabs, hidden
tabs keep their web views in the accessibility tree (12 web views at that
point), so `firstMatch` was another tab's and `RefusedRun` never appeared.
`UITestCase.selectedWebView(timeout:)` returns the first hittable web view,
falling back to `firstMatch`, and this test uses it. `waitForTextInWebView`
keeps `firstMatch`, since it also searches the whole app for the text. On
the mini the test failed at that line before and passed after.
