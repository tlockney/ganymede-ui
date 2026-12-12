#if os(iOS)
import XCTest

/// The Keyboard Shortcuts overlay on the iPad (#1170): ⌥⌘/ opens and closes it
/// from the page, with a keyboard attached.
@MainActor
final class IOSShortcutsOverlayUITests: GanymedeUITestCase {
    func testIPadKeyboardShortcutsOverlayOpensAndClosesOnItsKey() throws {
        try XCTSkipUnless(isPad, "iPad-only keyboard shortcut test")

        try writeNotebook(
            relativePath: "overlay.ipynb",
            cells: [markdownCell("Overlay prose"), codeCell("console.log('ipad-overlay');")]
        )
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp(openPath: "overlay.ipynb")
        waitForNotebookOpen(timeout: 35)
        waitForTextInWebView("Overlay prose", timeout: 25)
        let overlay = shortcutsOverlay
        XCTAssertFalse(overlay.exists)

        // Command mode, with the page holding the keyboard focus. The first
        // press after a launch may reach it as a bare `/`, which does nothing
        // there, so `typeShortcut` types it again (#1218).
        // DIAG round 4: from edit mode (a tap in the code cell), does the
        // page get ⌥⌘/ to open, ⌥⌘/ to close, reopen, and Esc to close?
        let web = selectedWebView()
        let code = web.textViews.firstMatch.exists ? web.textViews.firstMatch : webText("ipad-overlay")
        waitFor(code, timeout: 10).tap()
        Thread.sleep(forTimeInterval: 1.0)
        print("DIAG1248 r4 after code tap \(keylog)")
        for round in 1...3 {
            let opened = typeShortcut("/", modifierFlags: [.command, .option], retries: 2) { overlay.exists }
            print("DIAG1248 r4 round \(round) open=\(opened) \(keylog)")
            guard opened else { break }
            app.typeKey("/", modifierFlags: [.command, .option])
            let closedBySame = waitUntil(timeout: 5) { !overlay.exists }
            print("DIAG1248 r4 round \(round) closed by ⌥⌘/=\(closedBySame) \(keylog)")
            if !closedBySame { break }
            let reopened = typeShortcut("/", modifierFlags: [.command, .option], retries: 2) { overlay.exists }
            print("DIAG1248 r4 round \(round) reopen=\(reopened) \(keylog)")
            guard reopened else { break }
            app.typeKey(.escape, modifierFlags: [])
            let closedByEsc = waitUntil(timeout: 5) { !overlay.exists }
            print("DIAG1248 r4 round \(round) closed by Esc=\(closedByEsc) \(keylog)")
            if !closedByEsc {
                app.typeKey("/", modifierFlags: [.command, .option])
                _ = waitUntil(timeout: 5) { !overlay.exists }
            }
            // Back to edit mode for the next round.
            waitFor(code, timeout: 10).tap()
            Thread.sleep(forTimeInterval: 1.0)
        }
        XCTFail("DIAG round 4 only")
    }

    private var keylog: String {
        let el = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'keylog' OR value BEGINSWITH 'keylog'"))
            .firstMatch
        guard el.exists else { return "(no keylog element)" }
        return "label=\(el.label) value=\(String(describing: el.value))"
    }
}
#endif
