## 2026-12-16, iPad hidden tabs' web views leave the accessibility tree (#1227)

Why: `IPadTabHost` keeps every hydrated tab in a `ZStack` and sets
`.accessibilityHidden(!isSelected)` on each, yet XCUITest found every tab's
page, so VoiceOver could reach pages that weren't on screen.

What CI showed (a dump of `app.debugDescription` and, from the app, every
`WKWebView` with its superview chain, on the iPad simulator):

- SwiftUI's accessibility node for the `WebView` representable hands out the
  `WKWebView` itself, so `.accessibilityHidden` on the tab doesn't reach it.
- `accessibilityElementsHidden = true` on the `WKWebView` reads back false
  at once. Set on its SwiftUI host (`UIKitPlatformViewHost`), its scroll view
  or its `WKContentView`, it sticks but the page stays in the tree.
- An empty `accessibilityElements` on the `WKWebView` takes the page out,
  and the in-app kernel's 1x1 web view with it when it is lent to that page.
  Nil gives WebKit's own back.
- The 12 web views seen before were three pages of nested elements (the
  SwiftUI node, the `WKWebView`, its web area), plus the kernel's page inside
  the page it was lent to; counting `app.webViews` can't tell pages apart.

- `WebView` and the reference's web view take `hidesFromAccessibility`, which
  the host sets to `!isSelected`; `updateUIView` calls
  `WKWebView.hidesFromAccessibility(_:)`, in `Touch/WebViewAccessibility.swift`
  so GanymedeTests-iOS, which compiles `APIReference.swift`, has it too. The
  views stay alive, so scroll,
  focus, undo and kernels keep.
- `testIPadHiddenTabsWebViewsStayOutOfTheAccessibilityTree` opens three
  notebooks and the reference and asserts, for each selection, which pages'
  documents (labeled with the notebook's name) are in the tree: only the
  selected one's, none while the reference shows. It replaces the by-hand
  VoiceOver check. On a failure it prints the tree to the log.
- Text file tabs too (review of #1451): `IPadTabHost` keeps a hydrated
  `.editor` tab's `CodeUITextView`, a representable's view, in the same
  `ZStack`. `EditorWindow` and `CodeTextView` take `hidesFromAccessibility`,
  and `CodeUITextView` answers for itself while it is set: not an element,
  elements hidden, no children; clearing it gives UIKit's answers back.
  `testIPadHiddenEditorTabStaysOutOfTheAccessibilityTree` opens a text file
  beside a notebook and asserts its text view leaves the tree when the
  notebook is selected and comes back when the file is.
