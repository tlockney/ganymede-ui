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
        waitFor(webText("Overlay prose"), timeout: 10).tap()
        let opened = typeShortcut("/", modifierFlags: [.command, .option]) { overlay.exists }
        print("DIAG1248 after ⌥⌘/ opened=\(opened) \(keylog)")
        if !opened {
            app.typeKey("h", modifierFlags: [])
            let byH = waitUntil(timeout: 3) { overlay.exists }
            print("DIAG1248 after h opened=\(byH) \(keylog)")
            app.typeKey("/", modifierFlags: [.command])
            print("DIAG1248 after ⌘/ \(keylog)")
            app.typeKey("/", modifierFlags: [.option])
            print("DIAG1248 after ⌥/ \(keylog)")
            // Second probe: put the caret in the code cell's editor, which
            // makes the web view first responder if anything does.
            waitFor(webText("ipad-overlay"), timeout: 10).tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            app.typeKey("q", modifierFlags: [])
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            print("DIAG1248 after tap code + q \(keylog)")
            app.typeKey(.escape, modifierFlags: [])
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            print("DIAG1248 after esc \(keylog)")
            let byEdit = typeShortcut("/", modifierFlags: [.command, .option], retries: 3) { overlay.exists }
            print("DIAG1248 after edit+esc ⌥⌘/ opened=\(byEdit) \(keylog)")
            // Third probe: tap the prose again now the view has held focus.
            if byEdit {
                app.typeKey(.escape, modifierFlags: [])
                waitForDisappear(overlay, timeout: 10)
            }
            waitFor(webText("Overlay prose"), timeout: 10).tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let again = typeShortcut("/", modifierFlags: [.command, .option], retries: 2) { overlay.exists }
            print("DIAG1248 after prose tap 2 ⌥⌘/ opened=\(again) \(keylog)")
        }
        XCTAssertTrue(opened)

        // The same key closes it and opens it again, and Esc closes it too.
        // A run on CI had the reopening press come to nothing once, so it
        // gets the same retries; a page that lost the keyboard would still
        // fail here.
        app.typeKey("/", modifierFlags: [.command, .option])
        waitForDisappear(overlay, timeout: 10)
        XCTAssertTrue(
            typeShortcut("/", modifierFlags: [.command, .option], retries: 2) { overlay.exists },
            "⌥⌘/ didn't open the overlay again after it closed")
        app.typeKey(.escape, modifierFlags: [])
        waitForDisappear(overlay, timeout: 10)
    }

    private var keylog: String {
        let el = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'keylog' OR value BEGINSWITH 'keylog'"))
            .firstMatch
        guard el.exists else { return "(no keylog element)" }
        return "\(el.label) / \(String(describing: el.value))"
    }
}
#endif
