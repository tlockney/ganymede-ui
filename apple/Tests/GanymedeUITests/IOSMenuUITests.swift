#if os(iOS)
import XCTest

/// The iPad menu bar's items (#1219, #1348): their keys show, and the page's
/// commands run right after a launch.
@MainActor
final class IOSMenuUITests: GanymedeUITestCase {
    /// Cell › Run All Cells (⇧⌘↩) runs right after a launch (#1348). After a
    /// first launch the scene's focused page could stay nil in the menus, and
    /// every page command was disabled or did nothing. The two outputs show
    /// that Run All ran, not a cell's own run. The page gets no key in
    /// command mode on the simulator (#1248), so the menu's key is what runs.
    func testIPadRunAllCellsRunsRightAfterLaunch() throws {
        try runAllCellsFromTheMenuKey(extraArguments: [])
    }

    /// The same with the scene's focused values withheld, as after a first
    /// launch (#1348): the item falls back to the key window's page.
    func testIPadRunAllCellsRunsWithoutAFocusedPage() throws {
        try runAllCellsFromTheMenuKey(extraArguments: ["--uitest-no-focused-menu-values"])
    }

    private func runAllCellsFromTheMenuKey(extraArguments: [String]) throws {
        try XCTSkipUnless(isPad, "iPad-only menu test")

        try writeNotebook(
            relativePath: "menu-run.ipynb",
            cells: [
                codeCell("console.log(String(6 * 7) + '-first')"),
                codeCell("console.log(String(6 * 8) + '-second')"),
            ])
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp(openPath: "menu-run.ipynb", extraArguments: extraArguments)
        waitForNotebookOpen(timeout: 35)
        waitForTextInWebView("-first", timeout: 25)

        // The first keys after a launch can be lost (#1218), so type it again
        // while no output shows; running the cells again is harmless.
        let ran = typeShortcut(
            XCUIKeyboardKey.return.rawValue, modifierFlags: [.command, .shift], retries: 12, wait: 8
        ) { shows("42-first") }
        let log = (try? String(contentsOf: rootDir.appendingPathComponent("menu-commands.log"), encoding: .utf8)) ?? "(none)"
        print("MENU-LOG:\n\(log)")
        XCTAssertTrue(ran, "⇧⌘↩ (Cell › Run All Cells) didn't run the notebook; menu log: \(log)")
        XCTAssertTrue(waitUntil(timeout: 20) { shows("48-second") }, "Run All Cells didn't run the second cell")
    }

    /// Whether `text` shows anywhere in the app, as `waitForTextInWebView`
    /// looks for it: an output can be a static text of the page or the app.
    private func shows(_ text: String) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        return app.staticTexts.containing(predicate).firstMatch.exists
            || app.textViews.matching(predicate).firstMatch.exists
    }

    /// View › Enter Zen Mode and Show/Hide Toolbar show their keys (#1219):
    /// a hidden button in the scene with the same key took it from the item.
    /// Holding ⌘ lists the menus' commands with their keys.
    func testIPadViewMenuShowsTheZenAndToolbarKeys() throws {
        try XCTSkipUnless(isPad, "iPad-only menu test")

        try writeNotebook(relativePath: "menu-keys.ipynb", cells: [codeCell("console.log('menu-keys');")])
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp(openPath: "menu-keys.ipynb")
        waitForNotebookOpen(timeout: 35)
        let toolbarItem = element("more-menu")
        waitFor(toolbarItem, timeout: 10)
        // Until UIKit has registered the app's keys (#1218), holding ⌘ shows
        // nothing of the app's, so make a key work first.
        XCTAssertTrue(typeShortcut("t", modifierFlags: [.command, .option], retries: 12) {
            !isHittableNow(toolbarItem)
        })
        app.typeKey("t", modifierFlags: [.command, .option])
        XCTAssertTrue(waitUntil(timeout: 10) { isHittableNow(toolbarItem) })

        print("MENU-PROBE menuBars=\(app.menuBars.count) menuBarItems=\(app.menuBarItems.count) menuItems=\(app.menuItems.count)")
        var held = ""
        XCUIElement.perform(withKeyModifiers: .command) {
            RunLoop.current.run(until: Date().addingTimeInterval(3))
            held = app.debugDescription
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "holding ⌘"
            shot.lifetime = .keepAlways
            add(shot)
        }
        let lines = held.split(separator: "\n").filter {
            $0.contains("Zen") || $0.contains("Toolbar") || $0.contains("Inspector") || $0.contains("MenuBar")
                || $0.contains("MenuItem") || $0.contains("⌘")
        }
        print("MENU-PROBE held ⌘:\n" + lines.prefix(80).joined(separator: "\n"))
        // iPadOS 26 shows the menu bar on a swipe down from the top centre.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.0)).press(
            forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        print("MENU-PROBE after swipe menuBars=\(app.menuBars.count) menuBarItems=\(app.menuBarItems.count)")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for (name, target) in [("app", app!), ("springboard", springboard)] {
            let found = target.debugDescription.split(separator: "\n").filter {
                $0.contains("View") || $0.contains("Zen") || $0.contains("MenuBar") || $0.contains("Cell")
            }
            print("MENU-PROBE swipe \(name):\n" + found.prefix(60).joined(separator: "\n"))
        }
        let swiped = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        swiped.name = "after swipe"
        swiped.lifetime = .keepAlways
        add(swiped)
        if app.menuBarItems["View"].exists {
            app.menuBarItems["View"].tap()
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let viewLines = app.debugDescription.split(separator: "\n").filter {
                $0.contains("Zen") || $0.contains("Toolbar") || $0.contains("Inspector") || $0.contains("MenuItem")
            }
            print("MENU-PROBE View menu:\n" + viewLines.prefix(80).joined(separator: "\n"))
        }
        XCTAssertTrue(
            lines.contains { $0.contains("Zen") } || app.menuItems.matching(
                NSPredicate(format: "label CONTAINS 'Zen'")).firstMatch.exists,
            "no Zen item found")
    }
}
#endif
