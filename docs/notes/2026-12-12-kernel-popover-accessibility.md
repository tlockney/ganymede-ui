## 2026-12-12, Mac kernel popover missing from the accessibility tree (#1229)

On the macOS 26 runner the kernel popover showed on screen but its window
wasn't in the app's accessibility tree, so XCUITest couldn't find
`kernel-popover` and VoiceOver likely couldn't reach it. The popover was
shown against the toolbar pill's view, and on macOS 26 that view isn't an
element the toolbar exposes, so the popover hung off nothing.

`KernelPopoverPresenter.positioning(for:in:)` now shows it against the
window's frame view, at the pill's rect, so it still points at the pill.
A scratch UI Tests run with this change passed
`testToolbarLayoutStabilityInterruptKernelPopoverAndMemory` on macOS 26,
which failed on every run before. Clicks on the pill and outside the
popover are still judged against the pill itself, as before. When the pill
isn't inside the window's frame view, the popover is shown against the pill
as it was.
