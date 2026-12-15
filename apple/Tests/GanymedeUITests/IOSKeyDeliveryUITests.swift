#if os(iOS)
import XCTest

/// The iPad's hardware keys reach the notebook: right after it opens, with
/// no tap first (#1217), and in command mode, where WebKit gives the page no
/// keydown and the app hands it the press (#1347). `typeKey` on the simulator
/// sends hardware keyboard events, as a keyboard attached to an iPad does.
@MainActor
final class IOSKeyDeliveryUITests: GanymedeUITestCase {
    /// The page's code cell editors: a cell A or B inserts is a code cell.
    private var editorCount: Int {
        selectedWebView(timeout: 2).textViews.count
    }

    /// The app's key log (`--uitest-key-log`, KeyTrace.swift): where each
    /// press went, printed when a test fails.
    private func printKeyLog() {
        let file = rootDir.appendingPathComponent("key-log.txt")
        let log = (try? String(contentsOf: file, encoding: .utf8)) ?? "<no key log>"
        print("==== KEY LOG BEGIN\n\(log)==== KEY LOG END")
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0 { printKeyLog() }
        try super.tearDownWithError()
    }

    private func openNotebook(_ name: String, prose: String, code: String) throws {
        try writeNotebook(relativePath: name, cells: [markdownCell(prose), codeCell(code)])
        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp(openPath: name, extraArguments: ["--uitest-key-log"])
        waitForNotebookOpen(timeout: 35)
        waitForTextInWebView(prose, timeout: 25)
    }

    /// #1217: right after a notebook opens, with nothing tapped, a key goes
    /// to the notebook. Before, nothing was first responder, so the press
    /// reached neither the page nor anything else. B is typed once: a key
    /// with no modifier isn't changed after a launch as ⌘, ⌃, ⌥ and ⇧ ones
    /// can be (#1218). It also checks the page runs the press once: on CI
    /// WebKit passed that first press to the page too, after the app's.
    func testIPadKeysWorkRightAfterANotebookOpensWithNoTap() throws {
        try XCTSkipUnless(isPad, "iPad-only keyboard test")
        try openNotebook("first-key.ipynb", prose: "First key prose", code: "console.log('first-key');")
        let before = editorCount
        XCTAssertEqual(before, 1, "one code cell's editor")

        // B: insert a cell below, in command mode.
        app.typeKey("b", modifierFlags: [])
        XCTAssertTrue(
            waitUntil(timeout: 10) { editorCount == before + 1 },
            "B right after the notebook opened didn't insert a cell: \(editorCount) editors")

        // ?: the keyboard shortcuts overlay. Shift is a modifier, and in the
        // first seconds after a launch the simulator can drop it (#1218; on
        // CI `?` arrived as a bare `/`, which does nothing), so it's typed
        // again until the overlay shows.
        let overlay = shortcutsOverlay
        XCTAssertFalse(overlay.exists)
        XCTAssertTrue(typeShortcut("?", modifierFlags: [], retries: 12) { overlay.exists })
        // Closed by its menu key, which can be lost after a launch (#1218).
        XCTAssertTrue(typeShortcut("/", modifierFlags: [.command, .option], retries: 12) { !overlay.exists })
    }

    /// #1347: in command mode after a tap on a cell, the notebook's own keys
    /// reach the page: B and A insert cells, K and J move between them, X
    /// cuts one, and `?` and H open the shortcuts overlay.
    func testIPadCommandModeKeysReachThePage() throws {
        try XCTSkipUnless(isPad, "iPad-only keyboard test")
        try openNotebook("command-keys.ipynb", prose: "Command prose", code: "console.log('command-keys');")
        // Command mode, on the Markdown cell.
        waitFor(webText("Command prose"), timeout: 10).tap()
        let before = editorCount
        XCTAssertEqual(before, 1, "one code cell's editor")

        app.typeKey("b", modifierFlags: [])
        XCTAssertTrue(waitUntil(timeout: 10) { editorCount == before + 1 }, "B didn't insert a cell below")
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(waitUntil(timeout: 10) { editorCount == before + 2 }, "A didn't insert a cell above")

        // Cells: the Markdown cell, A's (active), B's, the code cell. K up
        // to the Markdown cell and X cuts it: its text goes. (Not D D: on CI
        // a `typeKey` can take over a second, longer than the page waits for
        // a chord's second key.)
        let prose = webText("Command prose")
        app.typeKey("k", modifierFlags: [])
        app.typeKey("x", modifierFlags: [])
        waitForDisappear(prose, timeout: 10)
        XCTAssertEqual(editorCount, before + 2, "X cut a code cell, not the Markdown cell K went to")
        // A's cell is active now; J down to B's, and X cuts it.
        app.typeKey("j", modifierFlags: [])
        app.typeKey("x", modifierFlags: [])
        XCTAssertTrue(waitUntil(timeout: 10) { editorCount == before + 1 }, "J then X didn't cut a cell")

        let overlay = shortcutsOverlay
        XCTAssertFalse(overlay.exists)
        app.typeKey("?", modifierFlags: [])
        waitFor(overlay, timeout: 10)
        XCTAssertTrue(typeShortcut("/", modifierFlags: [.command, .option], retries: 12) { !overlay.exists })
        // H opens it too.
        app.typeKey("h", modifierFlags: [])
        waitFor(overlay, timeout: 10)
        app.typeKey("/", modifierFlags: [.command, .option])
        waitForDisappear(overlay, timeout: 10)
    }
}
#endif
