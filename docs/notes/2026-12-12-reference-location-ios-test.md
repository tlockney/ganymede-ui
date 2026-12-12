## 2026-12-12, API Reference location: two test nits, and the real-WebKit test stays Mac-only (#1280)

- **`recordLocation`'s guards.** `testRecordingTheSameReferenceLocationIsNoChange`
  (Mac and iPad stores) checks with `withObservationTracking` that
  recording the location the tab already has fires no change, and that a
  new page or anchor does.
- **`try XCTUnwrap`.** The Mac store's
  `testRecordingTheReferenceLocationKeepsTheRequestToken` throws and
  unwraps the tab with `try XCTUnwrap`.
- **The real-WebKit navigation test stays macOS-only.** A first version
  ran `APIReferenceTests.testCoordinatorReportsThePagesOwnNavigationAndDoesNotReloadIt`
  on iOS too, with the web view in a `UIWindow` of its own. On CI the stub
  page never loaded: `GanymedeTests-iOS` has no host app, so the process
  has no `UIApplication` ("will not receive events"), WebKit's GPU and web
  processes took 6 to 12 seconds to start, and the GPU process then exited
  idle. A hostless test bundle can't host a live `WKWebView` on iOS. The
  iPad line for #1180 in #1206 stays until a UI test in
  `IOSReferenceTabUITests`, which runs in the app, covers it.
