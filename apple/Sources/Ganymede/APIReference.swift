import Foundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Offline cell API reference (`reference.html`, #423): resolves bundled files
/// from `web/` under a custom WebKit scheme so Help › API Reference and
/// Settings › Help › API Reference work completely offline without a running
/// local or remote server.
enum APIReferenceResources {
    static let windowID = "api-reference"
    static let title = "API Reference"
    static let scheme = "ganymede-reference"
    static let host = "app"
    static let pagePath = "/reference.html"
    static let pageURL = URL(string: "\(scheme)://\(host)\(pagePath)")!

    enum NavigationDecision: Equatable, Sendable {
        case allow
        case openExternally(URL)
        case cancel
    }

    enum NewWindowDecision: Equatable, Sendable {
        case loadInSelf(URL)
        case openExternally(URL)
        case cancel
    }

    /// Builds a URL to the bundled `reference.html`, optionally targeting a
    /// bundled reference page (`?page=…`) and heading anchor (`#…`).
    static func pageURL(page: String? = nil, anchor: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = pagePath
        if let page = page?.trimmingCharacters(in: .whitespacesAndNewlines), !page.isEmpty {
            components.queryItems = [URLQueryItem(name: "page", value: page)]
        }
        if let rawAnchor = anchor?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let trimmed = rawAnchor.hasPrefix("#") ? String(rawAnchor.dropFirst()) : rawAnchor
            if !trimmed.isEmpty {
                components.fragment = trimmed
            }
        }
        return components.url ?? pageURL
    }

    /// The bundled `web/` folder inside `bundle`.
    static func bundledRoot(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "web", withExtension: nil)
    }

    /// Whether `reference.html` exists as a regular file inside `root`.
    static func isAvailable(in root: URL?) -> Bool {
        guard let root else { return false }
        return file(for: pageURL, in: root) != nil
    }

    /// Resolves `url` to a regular file strictly inside `root`, refusing wrong
    /// schemes/hosts/ports, traversal segments, backslashes, control bytes,
    /// directories, missing files, and symlinks pointing outside `root`.
    static func file(for url: URL, in root: URL) -> URL? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host,
              url.port == nil
        else { return nil }
        let rawPath = url.path
        guard !rawPath.contains("\\"),
              !rawPath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f })
        else { return nil }
        let parts = rawPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard !parts.isEmpty,
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        else { return nil }
        let candidate = parts.reduce(root) { $0.appendingPathComponent(String($1)) }
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard resolved.path.hasPrefix(prefix) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return nil }
        return resolved
    }

    /// MIME type for a bundled asset served via `WKURLSchemeHandler`.
    static func mimeType(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "webmanifest": return "application/manifest+json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        default:
            return UTType(filenameExtension: file.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream"
        }
    }

    /// 200 OK HTTP response with explicit Content-Type, Content-Length, and
    /// `X-Content-Type-Options: nosniff`.
    static func response(for url: URL, file: URL, byteCount: Int) -> HTTPURLResponse? {
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": mimeType(for: file),
            "Content-Length": String(byteCount),
            "X-Content-Type-Options": "nosniff",
        ])
    }

    /// Whether `url` targets the bundled `/reference.html` document itself.
    static func isBundledReferencePage(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme
            && url.host?.lowercased() == host
            && url.port == nil
            && url.path == pagePath
    }

    /// Whether `url` is a safe external web or mail link to hand to the OS.
    static func isExternalNavigableURL(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() ?? "" {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return false }
            return true
        case "mailto":
            let recipient = url.absoluteString.dropFirst("mailto:".count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return !recipient.isEmpty
        default:
            return false
        }
    }

    /// Safe navigation policy for `WKNavigationDelegate.decidePolicyFor`:
    /// keeps `/reference.html` hash/page navigations inside the web view, opens
    /// clicked `http`/`https`/`mailto` links in the system browser, and cancels
    /// everything else (including `javascript:`, `file:`, `data:`, `ganymede:`,
    /// other bundled pages such as `index.html`, subframes, and unclicked
    /// external navigations).
    static func navigationDecision(
        for url: URL?,
        isLinkActivated: Bool,
        isMainFrame: Bool
    ) -> NavigationDecision {
        guard let url else { return .cancel }
        if isBundledReferencePage(url) {
            return isMainFrame ? .allow : .cancel
        }
        if url.absoluteString.lowercased() == "about:blank", !isLinkActivated, isMainFrame {
            return .allow
        }
        if isLinkActivated, isExternalNavigableURL(url) {
            return .openExternally(url)
        }
        return .cancel
    }

    /// Safe new-window policy for `WKUIDelegate.createWebViewWith` (`target="_blank"`
    /// or `window.open`).
    static func newWindowDecision(
        for url: URL?,
        isLinkActivated: Bool
    ) -> NewWindowDecision {
        guard let url else { return .cancel }
        if isBundledReferencePage(url) {
            return .loadInSelf(url)
        }
        if isLinkActivated, isExternalNavigableURL(url) {
            return .openExternally(url)
        }
        return .cancel
    }
}

/// Serves bundled `web/` assets synchronously to the offline API reference
/// `WKWebView` (#423).
final class APIReferenceSchemeHandler: NSObject, WKURLSchemeHandler {
    let root: URL

    init(root: URL) {
        self.root = root
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let method = (task.request.httpMethod ?? "GET").uppercased()
        guard method == "GET" || method == "HEAD" else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        guard let url = task.request.url,
              let file = APIReferenceResources.file(for: url, in: root),
              let data = try? Data(contentsOf: file)
        else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        guard let response = APIReferenceResources.response(for: url, file: file, byteCount: data.count) else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        if method != "HEAD" {
            task.didReceive(data)
        }
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// Owns the offline API reference `WKWebView`'s navigation policy, theme sync,
/// and crash recovery (#423).
@MainActor
final class APIReferenceWebCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    let root: URL
    private var loadedURL: URL?
    private var themeObserver: ThemeObserver?
    var openExternally: (URL) -> Void

    init(root: URL, openExternally: ((URL) -> Void)? = nil) {
        self.root = root
        self.openExternally = openExternally ?? Self.defaultOpenExternally
        super.init()
    }

    private static func defaultOpenExternally(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    private static func installPageScripts(on view: WKWebView) {
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(ThemeStore.shared.pageScript)
    }

    func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(APIReferenceSchemeHandler(root: root), forURLScheme: APIReferenceResources.scheme)
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.isInspectable = true
        Self.installPageScripts(on: view)
        themeObserver = observeAppTheme { [weak view] in
            guard let view else { return }
            Self.installPageScripts(on: view)
            view.evaluateJavaScript(ThemeStore.shared.updateScript, completionHandler: nil)
        }
        #if os(macOS)
        view.setValue(false, forKey: "drawsBackground")
        #else
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        #endif
        return view
    }

    func load(_ url: URL, in view: WKWebView) {
        guard loadedURL != url else { return }
        loadedURL = url
        Self.installPageScripts(on: view)
        view.load(URLRequest(url: url))
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let isLinkActivated = navigationAction.navigationType == .linkActivated
        switch APIReferenceResources.navigationDecision(
            for: navigationAction.request.url,
            isLinkActivated: isLinkActivated,
            isMainFrame: isMainFrame
        ) {
        case .allow:
            decisionHandler(.allow)
        case .openExternally(let url):
            openExternally(url)
            decisionHandler(.cancel)
        case .cancel:
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let isLinkActivated = navigationAction.navigationType == .linkActivated
        switch APIReferenceResources.newWindowDecision(
            for: navigationAction.request.url,
            isLinkActivated: isLinkActivated
        ) {
        case .loadInSelf(let url):
            webView.load(URLRequest(url: url))
        case .openExternally(let url):
            openExternally(url)
        case .cancel:
            break
        }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let target = webView.url ?? loadedURL ?? APIReferenceResources.pageURL
        Self.installPageScripts(on: webView)
        webView.load(URLRequest(url: target))
    }
}

#if os(macOS)
private struct APIReferenceWebView: NSViewRepresentable {
    let root: URL
    let url: URL

    func makeCoordinator() -> APIReferenceWebCoordinator {
        APIReferenceWebCoordinator(root: root)
    }

    func makeNSView(context: Context) -> WKWebView {
        let view = context.coordinator.makeWebView()
        context.coordinator.load(url, in: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.load(url, in: view)
    }
}
#else
private struct APIReferenceWebView: UIViewRepresentable {
    let root: URL
    let url: URL

    func makeCoordinator() -> APIReferenceWebCoordinator {
        APIReferenceWebCoordinator(root: root)
    }

    func makeUIView(context: Context) -> WKWebView {
        let view = context.coordinator.makeWebView()
        context.coordinator.load(url, in: view)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.load(url, in: view)
    }
}
#endif

/// Cross-platform offline API reference viewer (#423).
struct APIReferenceView: View {
    var url: URL = APIReferenceResources.pageURL
    var root: URL? = APIReferenceResources.bundledRoot()

    var body: some View {
        Group {
            if let root, APIReferenceResources.isAvailable(in: root) {
                APIReferenceWebView(root: root, url: url)
            } else {
                ContentUnavailableView(
                    "API Reference Unavailable",
                    systemImage: "books.vertical",
                    description: Text("The bundled offline API reference is not included in this build.")
                )
            }
        }
        .background(ThemeColor(.windowBackground), ignoresSafeAreaEdges: .all)
        .accessibilityIdentifier("api-reference-view")
    }
}

#if os(macOS)
/// Help › API Reference (#423): opens or focuses the dedicated offline API
/// reference window, even when no notebook window is open.
struct APIReferenceCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(APIReferenceResources.title) {
            NSApp.activate()
            openWindow(id: APIReferenceResources.windowID)
        }
    }
}

/// Dedicated macOS window for Help › API Reference (#423).
struct APIReferenceWindow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        APIReferenceView()
            .frame(minWidth: 560, minHeight: 420)
            .navigationTitle(APIReferenceResources.title)
            .toolbarBackground(appTheme.color(.windowBackground, for: colorScheme), for: .windowToolbar)
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
            .background(WindowReader { window in
                NotebookSurfaceTracker.shared.apply(to: window, usesPageSurface: true, theme: appTheme)
            })
    }
}
#else
/// Offline API reference screen pushed inside iPad/iPhone Settings › Help (#423).
struct APIReferenceScreen: View {
    let done: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        APIReferenceView()
            .navigationTitle(APIReferenceResources.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appTheme.color(.windowBackground, for: colorScheme), for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                }
            }
    }
}

/// Offline API reference presented as a page-sized sheet from the iPad menu
/// bar's Help › API Reference item (#423).
struct APIReferenceSheet: View {
    let done: () -> Void

    var body: some View {
        NavigationStack {
            APIReferenceScreen(done: done)
        }
        .presentationSizing(.page)
        .appTheme()
    }
}

/// Exposes Help › API Reference presentation to secondary iOS scenes
/// (`TerminalScene`, `EditorScene`) so the iPadOS menu bar works everywhere (#423).
private struct APIReferencePresenterModifier: ViewModifier {
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.showAPIReference, APIReferenceAction { shown = true })
            .sheet(isPresented: $shown) {
                APIReferenceSheet { shown = false }
            }
    }
}

extension View {
    func apiReferencePresenter() -> some View {
        modifier(APIReferencePresenterModifier())
    }
}
#endif
