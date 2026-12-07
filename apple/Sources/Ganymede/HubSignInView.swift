import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif
import WebKit

/// Owns the sign-in web view and mints one token once the Hub's token page
/// has loaded (#1271).
@MainActor
@Observable
final class HubSignInController: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Phase: Equatable {
        case loading
        /// A Hub page other than the token page is showing: its sign-in.
        case signingIn
        case minting
        case failed(String)
    }

    let server: HubServer
    private(set) var phase: Phase = .loading
    /// Called once with the new token.
    @ObservationIgnored var onToken: (String) -> Void = { _ in }
    /// A mint is in flight: a second `didFinish` meanwhile starts none.
    @ObservationIgnored private var minting = false
    /// The sheet was cancelled or has its token: a late result is ignored.
    @ObservationIgnored private var closed = false

    @ObservationIgnored lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        // No Hub cookie outlives the sheet.
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        return view
    }()

    init(server: HubServer) {
        self.server = server
        super.init()
    }

    func load() {
        guard !closed else { return }
        minting = false
        phase = .loading
        webView.load(URLRequest(url: server.tokenPageURL))
    }

    /// Cancel, or the sheet going away: a token made meanwhile stays on the
    /// Hub for the person to revoke, and is dropped here.
    func cancel() {
        closed = true
        webView.stopLoading()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !closed else { return }
        guard let url = webView.url, server.isTokenPage(url) else {
            if !minting { phase = .signingIn }
            return
        }
        mint()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    private func loadFailed(_ error: Error) {
        let nsError = error as NSError
        // A redirect or a new navigation cancels the one before it.
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        guard !closed, !minting else { return }
        phase = .failed(nsError.localizedDescription)
    }

    /// OAuth providers open their sign-in in a popup: show it in this view.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    private func mint() {
        guard !minting, !closed else { return }
        minting = true
        phase = .minting
        let arguments: [String: Any] = [
            "prefix": server.prefix,
            "note": HubServer.note(deviceName: Self.deviceName),
            "scope": server.scope,
        ]
        let view = webView
        Task { @MainActor [weak self] in
            let result: HubTokenResult
            do {
                // The page's scripts can't see the isolated world, and the
                // script runs only on the token page (`isTokenPage`).
                let value = try await view.callAsyncJavaScript(
                    HubServer.mintScript, arguments: arguments, in: nil, contentWorld: .defaultClient)
                result = HubTokenResult.from(value)
            } catch {
                result = .failed(status: nil, message: error.localizedDescription)
            }
            guard let self, !self.closed else { return }
            switch result {
            case .token(let token):
                self.closed = true
                self.onToken(token)
            case .failed(let status, let message):
                self.phase = .failed(HubTokenResult.failureText(status: status, message: message))
                self.minting = false
            }
        }
    }

    private static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #else
        UIDevice.current.name
        #endif
    }
}

#if os(macOS)
private struct HubWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct HubWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif

/// The sheet that signs in to a JupyterHub and hands back a token for one
/// server (#1271). It shows the Hub's address so the person sees where they
/// are signing in.
struct HubSignInView: View {
    let onToken: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var controller: HubSignInController

    init(server: HubServer, onToken: @escaping (String) -> Void) {
        self.onToken = onToken
        _controller = State(initialValue: HubSignInController(server: server))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign in with JupyterHub").font(.headline)
                    Text(controller.server.host)
                        .font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("hub-sign-in-host")
                }
                Spacer()
                Button("Cancel") {
                    controller.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("hub-sign-in-cancel")
            }
            .padding()
            Divider()
            HubWebView(webView: controller.webView)
            Divider()
            HStack {
                status
                Spacer()
                if case .failed = controller.phase {
                    Button("Try Again") { controller.load() }
                        .accessibilityIdentifier("hub-sign-in-retry")
                }
            }
            .padding()
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 680)
        #endif
        .onAppear {
            controller.onToken = { token in
                onToken(token)
                dismiss()
            }
            controller.load()
        }
        .onDisappear { controller.cancel() }
    }

    @ViewBuilder private var status: some View {
        switch controller.phase {
        case .loading:
            HStack { ProgressView().controlSize(.small); Text("Loading…") }
                .font(.caption)
        case .signingIn:
            Text("Sign in; Ganymede then asks the Hub for a token for this server.")
                .font(.caption).foregroundStyle(.secondary)
        case .minting:
            HStack { ProgressView().controlSize(.small); Text("Getting a token…") }
                .font(.caption)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red)
                .accessibilityIdentifier("hub-sign-in-error")
        }
    }
}
