import WebKit
import XCTest

/// Offline cell API reference resource resolution, URL builder, safe navigation
/// policy, and live offline WebView rendering (#423).
final class APIReferenceTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ganymede-api-ref-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("assets", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("reference-images/widgets", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("<!doctype html><title>Ref</title>".utf8)
            .write(to: root.appendingPathComponent("reference.html"))
        try Data("export const ok = true;".utf8)
            .write(to: root.appendingPathComponent("assets/reference-1.js"))
        try Data([0x89, 0x50, 0x4E, 0x47])
            .write(to: root.appendingPathComponent("reference-images/widgets/counter.png"))
    }

    override func tearDownWithError() throws {
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - URL builder

    func testPageURLBuilderFormatsDefaultPageAndAnchor() {
        XCTAssertEqual(
            APIReferenceResources.pageURL().absoluteString,
            "ganymede-reference://app/reference.html"
        )
        XCTAssertEqual(
            APIReferenceResources.pageURL(page: "device").absoluteString,
            "ganymede-reference://app/reference.html?page=device"
        )
        XCTAssertEqual(
            APIReferenceResources.pageURL(page: "widgets", anchor: "widget-model").absoluteString,
            "ganymede-reference://app/reference.html?page=widgets#widget-model"
        )
        XCTAssertEqual(
            APIReferenceResources.pageURL(page: " device ", anchor: " #device-info-options ").absoluteString,
            "ganymede-reference://app/reference.html?page=device#device-info-options"
        )
        XCTAssertEqual(
            APIReferenceResources.pageURL(page: "   ", anchor: "#").absoluteString,
            "ganymede-reference://app/reference.html"
        )
    }

    // MARK: - Offline availability & bundled file containment

    func testServesBundledReferenceAndAssetsOffline() throws {
        XCTAssertTrue(APIReferenceResources.isAvailable(in: root))

        let page = try XCTUnwrap(APIReferenceResources.file(for: APIReferenceResources.pageURL, in: root))
        XCTAssertEqual(page.lastPathComponent, "reference.html")

        let deepLink = APIReferenceResources.pageURL(page: "device", anchor: "device-info-options")
        let resolvedDeepLink = try XCTUnwrap(APIReferenceResources.file(for: deepLink, in: root))
        XCTAssertEqual(resolvedDeepLink.lastPathComponent, "reference.html")

        let script = try XCTUnwrap(APIReferenceResources.file(
            for: URL(string: "ganymede-reference://app/assets/reference-1.js?v=1")!,
            in: root
        ))
        XCTAssertEqual(try String(contentsOf: script, encoding: .utf8), "export const ok = true;")

        let image = try XCTUnwrap(APIReferenceResources.file(
            for: URL(string: "ganymede-reference://app/reference-images/widgets/counter.png")!,
            in: root
        ))
        XCTAssertEqual(image.lastPathComponent, "counter.png")
    }

    func testAvailabilityReturnsFalseWhenReferenceIsMissingOrDirectory() throws {
        XCTAssertFalse(APIReferenceResources.isAvailable(in: nil))

        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("ganymede-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        XCTAssertFalse(APIReferenceResources.isAvailable(in: empty))

        // A directory named reference.html must not count as an available HTML file.
        try FileManager.default.createDirectory(
            at: empty.appendingPathComponent("reference.html", isDirectory: true),
            withIntermediateDirectories: true
        )
        XCTAssertFalse(APIReferenceResources.isAvailable(in: empty))
    }

    func testRefusesTraversalDirectoriesForeignOriginsAndSymlinkEscapes() throws {
        for raw in [
            "ganymede-reference://app/../secret",
            "ganymede-reference://app/assets/%2E%2E/%2E%2E/secret",
            "ganymede-reference://app/assets/..%2F..%2Fsecret",
            "ganymede-reference://app/./reference.html",
            "ganymede-reference://app/",
            "ganymede-reference://app//etc/passwd",
            "ganymede-reference://app/assets",
            "ganymede-reference://app/missing.html",
            "ganymede-reference://app/assets%5Creference-1.js",
            "ganymede-reference://app/reference.html%00.txt",
            "ganymede-reference://other/reference.html",
            "ganymede-reference://app:8080/reference.html",
            "https://app/reference.html",
            "http://127.0.0.1:8888/reference.html",
            "file:///etc/passwd",
        ] {
            let url = try XCTUnwrap(URL(string: raw), raw)
            XCTAssertNil(APIReferenceResources.file(for: url, in: root), raw)
        }

        // Symlink inside root escaping to /etc must be rejected.
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("escape"),
            withDestinationURL: URL(fileURLWithPath: "/etc")
        )
        let escaped = URL(string: "ganymede-reference://app/escape/hosts")!
        XCTAssertNil(APIReferenceResources.file(for: escaped, in: root))
    }

    func testMimeTypesAndResponseHeaders() throws {
        XCTAssertEqual(APIReferenceResources.mimeType(for: URL(fileURLWithPath: "/a/reference.html")), "text/html; charset=utf-8")
        XCTAssertEqual(APIReferenceResources.mimeType(for: URL(fileURLWithPath: "/a/app.js")), "text/javascript; charset=utf-8")
        XCTAssertEqual(APIReferenceResources.mimeType(for: URL(fileURLWithPath: "/a/app.mjs")), "text/javascript; charset=utf-8")
        XCTAssertEqual(APIReferenceResources.mimeType(for: URL(fileURLWithPath: "/a/app.css")), "text/css; charset=utf-8")
        XCTAssertEqual(APIReferenceResources.mimeType(for: URL(fileURLWithPath: "/a/icon.svg")), "image/svg+xml")
        XCTAssertEqual(APIReferenceResources.mimeType(for: URL(fileURLWithPath: "/a/pic.png")), "image/png")
        XCTAssertEqual(APIReferenceResources.mimeType(for: URL(fileURLWithPath: "/a/font.woff2")), "font/woff2")
        XCTAssertEqual(APIReferenceResources.mimeType(for: URL(fileURLWithPath: "/a/manifest.webmanifest")), "application/manifest+json; charset=utf-8")

        let url = URL(string: "ganymede-reference://app/assets/reference-1.js")!
        let response = try XCTUnwrap(APIReferenceResources.response(for: url, file: url, byteCount: 23))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "text/javascript; charset=utf-8")
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Length"), "23")
        XCTAssertEqual(response.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
    }

    // MARK: - Safe navigation policy

    func testNavigationPolicyKeepsBundledReferenceInWebViewAndBlocksOtherLocalPages() throws {
        let allowed = [
            APIReferenceResources.pageURL,
            APIReferenceResources.pageURL(page: "device"),
            APIReferenceResources.pageURL(page: "widgets", anchor: "widget-model"),
            APIReferenceResources.pageURL(anchor: "device-info-options"),
        ]
        for url in allowed {
            XCTAssertEqual(
                APIReferenceResources.navigationDecision(for: url, isLinkActivated: false, isMainFrame: true),
                .allow,
                url.absoluteString
            )
            XCTAssertEqual(
                APIReferenceResources.navigationDecision(for: url, isLinkActivated: true, isMainFrame: true),
                .allow,
                url.absoluteString
            )
            // Subframe loads are always rejected.
            XCTAssertEqual(
                APIReferenceResources.navigationDecision(for: url, isLinkActivated: false, isMainFrame: false),
                .cancel,
                "subframe \(url.absoluteString)"
            )
        }

        // Other bundled pages and wrong hosts/ports must not load in the reference view.
        for raw in [
            "ganymede-reference://app/index.html",
            "ganymede-reference://app/kernel.html",
            "ganymede-reference://app/assets/reference-1.js",
            "ganymede-reference://other/reference.html",
            "ganymede-reference://app:8888/reference.html",
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(
                APIReferenceResources.navigationDecision(for: url, isLinkActivated: true, isMainFrame: true),
                .cancel,
                raw
            )
        }

        // Internal WebKit about:blank is allowed only when not link-activated.
        let aboutBlank = URL(string: "about:blank")!
        XCTAssertEqual(
            APIReferenceResources.navigationDecision(for: aboutBlank, isLinkActivated: false, isMainFrame: true),
            .allow
        )
        XCTAssertEqual(
            APIReferenceResources.navigationDecision(for: aboutBlank, isLinkActivated: true, isMainFrame: true),
            .cancel
        )
        XCTAssertEqual(
            APIReferenceResources.navigationDecision(for: URL(string: "about:srcdoc")!, isLinkActivated: false, isMainFrame: true),
            .cancel
        )
    }

    func testNavigationPolicyOpensClickedExternalLinksAndRejectsUnsafeSchemes() throws {
        let external = [
            "https://ganymede-server.com/docs/cell-api/",
            "https://github.com/tlockney/ganymede-ui",
            "http://example.com/guide",
            "mailto:support@ganymede-server.com",
        ]
        for raw in external {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(
                APIReferenceResources.navigationDecision(for: url, isLinkActivated: true, isMainFrame: true),
                .openExternally(url),
                raw
            )
            // Unclicked/scripted navigations must never pop open the external browser.
            XCTAssertEqual(
                APIReferenceResources.navigationDecision(for: url, isLinkActivated: false, isMainFrame: true),
                .cancel,
                "unclicked \(raw)"
            )
        }

        let blocked = [
            "javascript:alert(1)",
            "file:///etc/passwd",
            "data:text/html,<script>alert(1)</script>",
            "blob:ganymede-reference://app/00000000-0000-0000-0000-000000000000",
            "ganymede://run?path=/tmp/evil.ipynb",
            "ganymede://open?path=/tmp/a.ipynb",
            "ftp://example.com/file",
            "tel:+15551234567",
            "https://",
            "http://",
            "mailto:",
        ]
        for raw in blocked {
            let url = URL(string: raw)
            XCTAssertEqual(
                APIReferenceResources.navigationDecision(for: url, isLinkActivated: true, isMainFrame: true),
                .cancel,
                raw
            )
            XCTAssertEqual(
                APIReferenceResources.navigationDecision(for: url, isLinkActivated: false, isMainFrame: true),
                .cancel,
                "unclicked \(raw)"
            )
        }
        XCTAssertEqual(
            APIReferenceResources.navigationDecision(for: nil, isLinkActivated: true, isMainFrame: true),
            .cancel
        )
    }

    func testNewWindowPolicyHandlesTargetBlankExternalAndSamePageLinks() throws {
        let samePage = APIReferenceResources.pageURL(page: "widgets", anchor: "widget-model")
        XCTAssertEqual(
            APIReferenceResources.newWindowDecision(for: samePage, isLinkActivated: true),
            .loadInSelf(samePage)
        )
        XCTAssertEqual(
            APIReferenceResources.newWindowDecision(
                for: URL(string: "ganymede-reference://app/index.html")!,
                isLinkActivated: true
            ),
            .cancel
        )

        let docs = URL(string: "https://ganymede-server.com/docs/")!
        XCTAssertEqual(
            APIReferenceResources.newWindowDecision(for: docs, isLinkActivated: true),
            .openExternally(docs)
        )
        XCTAssertEqual(
            APIReferenceResources.newWindowDecision(for: docs, isLinkActivated: false),
            .cancel
        )

        for raw in ["javascript:alert(1)", "file:///etc/passwd", "ganymede://run?path=/tmp/a.ipynb"] {
            XCTAssertEqual(
                APIReferenceResources.newWindowDecision(for: URL(string: raw), isLinkActivated: true),
                .cancel,
                raw
            )
        }
    }

    // MARK: - Theme sync bridge

    func testAppThemeBridgeScriptsIncludeCuratedThemeAndAppearance() {
        let nordDark = AppThemeSetting(theme: "nord", appearance: .dark)
        let pageScript = AppTheme.pageScript(for: nordDark)
        XCTAssertTrue(pageScript.source.contains("\"theme\":\"nord\""))
        XCTAssertTrue(pageScript.source.contains("\"appearance\":\"dark\""))

        let update = AppTheme.updateScript(for: AppThemeSetting(theme: "solarized", appearance: .light))
        XCTAssertTrue(update.contains("window.ganymedeSetTheme?."))
        XCTAssertTrue(update.contains("\"theme\":\"solarized\""))
        XCTAssertTrue(update.contains("\"appearance\":\"light\""))
    }

    // MARK: - Live offline WKWebView verification (macOS)

    #if os(macOS)
    @MainActor
    func testOfflineWebViewRendersBundledReferenceAndSyncsThemeLive() async throws {
        let buildWeb = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // GanymedeTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .appendingPathComponent("build/web", isDirectory: true)
        guard APIReferenceResources.isAvailable(in: buildWeb) else {
            throw XCTSkip("apple/build/web/reference.html not built yet")
        }

        let coordinator = APIReferenceWebCoordinator(root: buildWeb)
        let webView = coordinator.makeWebView()
        webView.frame = NSRect(x: 0, y: 0, width: 960, height: 720)
        coordinator.load(APIReferenceResources.pageURL, in: webView)

        // Wait for reference.html's module script to render the bundled device reference offline.
        let deadline = Date().addingTimeInterval(15)
        var headingText: String?
        while Date() < deadline {
            if let text = try? await webView.evaluateJavaScript(
                "document.querySelector('#reference-root .ref-content h1')?.textContent ?? ''"
            ) as? String, !text.isEmpty {
                headingText = text
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let renderedHeading = try XCTUnwrap(headingText, "reference.html did not render offline in WKWebView")
        XCTAssertTrue(
            renderedHeading.lowercased().contains("reference"),
            "unexpected rendered heading: \(renderedHeading)"
        )

        // Verify live #1003 theme + appearance sync via AppTheme.updateScript.
        _ = try await webView.evaluateJavaScript(
            AppTheme.updateScript(for: AppThemeSetting(theme: "nord", appearance: .dark))
        )
        let nordTheme = try await webView.evaluateJavaScript("document.documentElement.dataset.appTheme") as? String
        let nordScheme = try await webView.evaluateJavaScript("document.documentElement.dataset.theme") as? String
        let nordBg = try await webView.evaluateJavaScript(
            "document.documentElement.style.getPropertyValue('--window-bg')"
        ) as? String
        XCTAssertEqual(nordTheme, "nord")
        XCTAssertEqual(nordScheme, "dark")
        XCTAssertFalse((nordBg ?? "").isEmpty)

        _ = try await webView.evaluateJavaScript(
            AppTheme.updateScript(for: AppThemeSetting(theme: "solarized", appearance: .light))
        )
        let solarizedTheme = try await webView.evaluateJavaScript("document.documentElement.dataset.appTheme") as? String
        let solarizedScheme = try await webView.evaluateJavaScript("document.documentElement.dataset.theme") as? String
        let solarizedBg = try await webView.evaluateJavaScript(
            "document.documentElement.style.getPropertyValue('--window-bg')"
        ) as? String
        XCTAssertEqual(solarizedTheme, "solarized")
        XCTAssertEqual(solarizedScheme, "light")
        XCTAssertNotEqual(solarizedBg, nordBg)
    }
    #endif
}
