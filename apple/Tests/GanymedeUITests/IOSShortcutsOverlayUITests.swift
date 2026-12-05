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
        XCTAssertTrue(typeShortcut("/", modifierFlags: [.command, .option]) { overlay.exists })

        // Keys are registered by now: the same key closes it, and Esc does too.
        app.typeKey("/", modifierFlags: [.command, .option])
        waitForDisappear(overlay, timeout: 10)
        app.typeKey("/", modifierFlags: [.command, .option])
        waitFor(overlay, timeout: 10)
        app.typeKey(.escape, modifierFlags: [])
        waitForDisappear(overlay, timeout: 10)
    }
}
#endif
