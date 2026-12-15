## 2026-12-15, iPad hidden tabs' web views leave the accessibility tree (#1227)

Why: `IPadTabHost` set `.accessibilityHidden(!isSelected)` on every tab, yet
XCUITest found every tab's `WKWebView` (12 at one point), so VoiceOver could
reach pages that weren't on screen. SwiftUI's modifier sets the flag on the
representable's wrapper view; the `WKWebView` inside kept its own page content
in the tree.

- `WebView` and the reference's web view take `hidesFromAccessibility` and set
  `accessibilityElementsHidden` on the `WKWebView` itself; the host passes
  `!isSelected`. The views stay alive, so scroll, focus, undo and kernels keep.
- `testIPadHiddenTabsWebViewsStayOutOfTheAccessibilityTree` opens three
  notebooks and the reference tab and asserts `app.webViews.count == 1` for
  each selection. It replaces the by-hand VoiceOver check.
- `selectedWebView` no longer picks the hittable web view among many (#1190);
  it waits for the only one.
