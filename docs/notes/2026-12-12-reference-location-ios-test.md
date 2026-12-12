## 2026-12-12, API Reference location: the real-WebKit test on iOS, and two test nits (#1280)

- **Real-WebKit navigation test on iOS.**
  `APIReferenceTests.testCoordinatorReportsThePagesOwnNavigationAndDoesNotReloadIt`
  was macOS-only because on the iOS simulator a `WKWebView` with no window
  never loaded the stub page. `GanymedeTests-iOS` has no host app, so
  `loadStubPage` now gives the web view a visible `UIWindow` of its own
  (kept in `stubWindow` until tear down), and the test runs on both
  platforms. The other stub-page tests stay macOS-only.
- **`recordLocation`'s guards.** `testRecordingTheSameReferenceLocationIsNoChange`
  (Mac and iPad stores) checks with `withObservationTracking` that
  recording the location the tab already has fires no change, and that a
  new page or anchor does.
- **`try XCTUnwrap`.** The Mac store's
  `testRecordingTheReferenceLocationKeepsTheRequestToken` throws and
  unwraps the tab with `try XCTUnwrap`.

If the iOS run of the navigation test passes, the iPad line for #1180 in
#1206 can go.
