#if os(iOS)
import XCTest

/// iPad Zen mode (#1173): ⌃⌘Z hides and restores the sidebar and toolbar, and
/// rotating in Zen mode doesn't bring the sidebar back.
@MainActor
final class IOSZenUITests: GanymedeUITestCase {
    func testIPadZenModeHidesAndRestoresSidebarAndToolbar() throws {
        try XCTSkipUnless(isPad, "iPad-only Zen mode test")

        try writeNotebook(relativePath: "zen.ipynb", cells: [codeCell("console.log('ipad-zen');")])
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp(openPath: "zen.ipynb")
        waitForNotebookOpen(timeout: 35)
        let sidebar = element("sidebar-tab-files")
        let toolbarItem = element("more-menu")
        waitFor(sidebar, timeout: 10)
        waitFor(toolbarItem, timeout: 10)

        app.typeKey("z", modifierFlags: [.control, .command])
        waitForDisappear(sidebar, timeout: 10)
        waitForDisappear(toolbarItem, timeout: 10)

        // Rotating to portrait and back in Zen mode leaves the sidebar hidden.
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(sidebar.exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(sidebar.exists, "widening in Zen mode keeps the sidebar hidden")
        XCTAssertFalse(toolbarItem.exists)

        app.typeKey("z", modifierFlags: [.control, .command])
        waitFor(sidebar, timeout: 10)
        waitFor(toolbarItem, timeout: 10)
    }

    /// ⌥⌘T hides and shows the toolbar alone: the sidebar stays (#1173).
    /// The palette path (⇧⌘P, "Enter Zen Mode") isn't covered here: no iOS UI
    /// test drives the page's palette, and the page's own test covers its rows.
    func testIPadToolbarToggleLeavesTheSidebar() throws {
        try XCTSkipUnless(isPad, "iPad-only toolbar test")

        try writeNotebook(relativePath: "bar.ipynb", cells: [codeCell("console.log('ipad-bar');")])
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp(openPath: "bar.ipynb")
        waitForNotebookOpen(timeout: 35)
        let sidebar = element("sidebar-tab-files")
        let toolbarItem = element("more-menu")
        waitFor(sidebar, timeout: 10)
        waitFor(toolbarItem, timeout: 10)

        app.typeKey("t", modifierFlags: [.command, .option])
        waitForDisappear(toolbarItem, timeout: 10)
        XCTAssertTrue(sidebar.exists, "only the toolbar goes")

        app.typeKey("t", modifierFlags: [.command, .option])
        waitFor(toolbarItem, timeout: 10)
        XCTAssertTrue(sidebar.exists)
    }
}
#endif
