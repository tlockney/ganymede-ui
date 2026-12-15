#if os(iOS)
import XCTest

/// The iPad menu bar's items (#1219, #1348): their keys show, and the page's
/// commands run right after a launch.
@MainActor
final class IOSMenuUITests: GanymedeUITestCase {
    /// Cell › Run All Cells, chosen from the menu bar, runs right after a
    /// launch (#1348). After a first launch the scene's focused page could
    /// stay nil in the menus, and every page command was disabled or did
    /// nothing. The two outputs show that Run All ran, not one cell.
    func testIPadRunAllCellsRunsRightAfterLaunch() throws {
        try runAllCellsFromTheMenu(extraArguments: [])
    }

    /// The same with the scene's focused values withheld, as after a first
    /// launch (#1348): the item falls back to the key scene's page.
    func testIPadRunAllCellsRunsWithoutAFocusedPage() throws {
        try runAllCellsFromTheMenu(extraArguments: ["--uitest-no-focused-menu-values"])
    }

    private func runAllCellsFromTheMenu(extraArguments: [String]) throws {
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

        // The menu bar's Cell › Run All Cells, chosen as a person would: a
        // key press can be lost after a launch (#1218, #1217), the menu isn't.
        let item = try menuBarItem("Run All Cells", in: "Cell")
        item.tap()
        let ran = waitUntil(timeout: 60) { shows("42-first") }
        let log = (try? String(contentsOf: rootDir.appendingPathComponent("menu-commands.log"), encoding: .utf8)) ?? "(none)"
        print("MENU-LOG:\n\(log)")
        XCTAssertTrue(ran, "Cell › Run All Cells didn't run the notebook; menu log: \(log)")
        XCTAssertTrue(waitUntil(timeout: 20) { shows("48-second") }, "Run All Cells didn't run the second cell")
    }

    /// View › Enter Zen Mode and Show/Hide Toolbar show their keys (#1219):
    /// a hidden button in the scene with the same key took it from the item.
    func testIPadViewMenuShowsTheZenAndToolbarKeys() throws {
        try XCTSkipUnless(isPad, "iPad-only menu test")

        try writeNotebook(relativePath: "menu-keys.ipynb", cells: [codeCell("console.log('menu-keys');")])
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp(openPath: "menu-keys.ipynb")
        waitForNotebookOpen(timeout: 35)

        // SpringBoard's menu item says its key after its title: "Show
        // Inspector, , 0" for ⌥⌘0 (the modifiers aren't in the label). An
        // item whose key a hidden button took says none.
        let zen = try menuBarItem("Enter Zen Mode", in: "View")
        let toolbar = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Hide Toolbar")).firstMatch
        let inspector = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Show Inspector")).firstMatch
        XCTAssertTrue(toolbar.exists && inspector.exists, "the View menu lists Hide Toolbar and Show Inspector")
        print("MENU-PROBE labels: [\(zen.label)] [\(toolbar.label)] [\(inspector.label)]")
        XCTAssertTrue(inspector.label.hasSuffix(", 0"), "Show Inspector's label: \(inspector.label)")
        XCTAssertTrue(zen.label.hasSuffix(", z"), "Enter Zen Mode shows no ⌃⌘Z: \(zen.label)")
        XCTAssertTrue(toolbar.label.hasSuffix(", t"), "Hide Toolbar shows no ⌥⌘T: \(toolbar.label)")
    }

    private var springboard: XCUIApplication {
        XCUIApplication(bundleIdentifier: "com.apple.springboard")
    }

    /// The item `title` of the menu bar's menu `menu`. iPadOS 26 shows the
    /// app's menu bar, which SpringBoard draws, on a swipe down from the top
    /// centre; the test opens it and the menu, and the item is
    /// SpringBoard's too.
    private func menuBarItem(_ title: String, in menu: String) throws -> XCUIElement {
        let menuButton = springboard.buttons[menu].firstMatch
        for _ in 0..<3 where !menuButton.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.0)).press(
                forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
            _ = menuButton.waitForExistence(timeout: 3)
        }
        guard menuButton.exists else { throw MenuBarError(message: "The menu bar didn't show \(menu)") }
        menuButton.tap()
        let predicate = NSPredicate(format: "label BEGINSWITH %@", title)
        let item = springboard.descendants(matching: .any).matching(predicate).firstMatch
        if !item.waitForExistence(timeout: 5) {
            let dump = springboard.debugDescription.split(separator: "\n").suffix(80).joined(separator: "\n")
            print("MENU-PROBE no \(title) in \(menu):\n\(dump)")
            throw MenuBarError(message: "The \(menu) menu has no \(title)")
        }
        return item
    }

    private struct MenuBarError: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    /// Whether `text` shows anywhere in the app, as `waitForTextInWebView`
    /// looks for it: an output can be a static text of the page or the app.
    private func shows(_ text: String) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        return app.staticTexts.containing(predicate).firstMatch.exists
            || app.textViews.matching(predicate).firstMatch.exists
    }
}
#endif
