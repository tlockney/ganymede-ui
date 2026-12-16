#if os(iOS) && DEBUG
import UIKit
import WebKit

/// Diagnostics for #1227, under `-UITesting` only: every `WKWebView` in the
/// app's windows, with its superview chain, written once a second to
/// `.uitest-webviews.txt` in the test's root folder for the test to print.
@MainActor
enum UITestWebViewReport {
    static let fileName = ".uitest-webviews.txt"
    private static var notes: [String] = []

    /// Records an event for the report, with the time.
    static func note(_ text: String) {
        guard UITestHarness.active != nil else { return }
        notes.append("\(Date().timeIntervalSince1970) \(text)")
        if notes.count > 200 { notes.removeFirst(notes.count - 200) }
    }

    static func run() async {
        guard let root = UITestHarness.active?.root else { return }
        let file = root.appendingPathComponent(fileName)
        while !Task.isCancelled {
            try? report().write(to: file, atomically: true, encoding: .utf8)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    static func report() -> String {
        var lines: [String] = []
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                lines.append("window \(type(of: window)) \(window.frame) key=\(window.isKeyWindow)")
                collect(window, window: window, into: &lines)
            }
        }
        lines.append("notes:")
        lines += notes
        return lines.joined(separator: "\n") + "\n"
    }

    private static func collect(_ view: UIView, window: UIWindow, into lines: inout [String]) {
        if let web = view as? WKWebView {
            lines.append(describe(web, window: window))
        }
        for subview in view.subviews {
            collect(subview, window: window, into: &lines)
        }
    }

    private static func describe(_ web: WKWebView, window: UIWindow) -> String {
        let url = web.url?.absoluteString ?? "nil"
        let purpose: String
        if web.bounds.width <= 1 && web.bounds.height <= 1 {
            purpose = "1x1 helper"
        } else if url.contains("kernel") {
            purpose = "kernel"
        } else if url.contains("reference") || url.hasPrefix("file:") {
            purpose = "reference"
        } else {
            purpose = "page"
        }
        var chain: [String] = []
        var current: UIView? = web
        while let view = current {
            chain.append(
                "\(type(of: view))[h=\(view.isHidden) a=\(view.alpha) axHidden=\(view.accessibilityElementsHidden)"
                    + " axEl=\(view.isAccessibilityElement) axEls=\(view.accessibilityElements?.count ?? -1)]"
            )
            current = view.superview
        }
        let content = web.scrollView.subviews.first { "\(type(of: $0))".contains("Content") }
        return "WKWebView \(purpose) now=\(Date().timeIntervalSince1970) content=\(content.map { "\(type(of: $0)) axHidden=\($0.accessibilityElementsHidden)" } ?? "none") frame=\(web.convert(web.bounds, to: window)) url=\(url.prefix(160))\n  "
            + chain.joined(separator: "\n  < ")
    }
}
#endif
