#if os(iOS)
import XCTest

/// The iPad's API Reference tab (#1160): the capsule's last tab lists the
/// bundled offline reference, and picking an entry opens its page in a main
/// view tab beside the notebooks — one reference tab, whichever entries are
/// picked, and the index stays in the sidebar while it shows.
@MainActor
final class IOSReferenceTabUITests: GanymedeUITestCase {
    func testTheReferenceTabListsTheIndexAndOpensAPageInATab() throws {
        try XCTSkipUnless(isPad, "iPad-only reference tab test")

        try writeNotebook(
            relativePath: "guide.ipynb",
            cells: [markdownCell("# Guide\n\nIntro prose.")]
        )

        XCUIDevice.shared.orientation = .landscapeLeft
        launchApp(openPath: "guide.ipynb")
        waitForNotebookOpen(timeout: 35)
        waitForTextInWebView("Intro prose", timeout: 25)
        waitFor(element("ipad-tab-strip"), timeout: 15)

        // The capsule carries the Reference tab on the iPad now, last (#1160).
        waitFor(element("sidebar-tab-reference"), timeout: 15).tap()

        // The tab's pane replaces the sidebar's list: the filter and the
        // bundled index, page by page.
        waitFor(element("reference-filter"), timeout: 15)
        waitFor(element("reference-pages"), timeout: 15)

        // A sidebar shortcut still reaches the sidebar while the reference
        // pane stands in for its list (#1160): ⌘4 switches it to Find at
        // once, rather than waiting to replay and overriding a later tap.
        app.typeKey("4", modifierFlags: .command)
        waitFor(element("find-field"), timeout: 15)
        XCTAssertFalse(element("reference-pages").exists, "the index gave way to Find")

        // Back to the index for a pick.
        waitFor(element("sidebar-tab-reference"), timeout: 15).tap()
        waitFor(element("reference-pages"), timeout: 15)

        let entry = app.buttons
            .containing(NSPredicate(format: "label CONTAINS 'jupyter.display'"))
            .firstMatch
        waitFor(entry, timeout: 20)
        add(screenshot("ipad-reference-index.png"))

        // An entry opens the page in a main-view tab, not in the sidebar.
        entry.tap()
        waitFor(tabStripButton(containing: "API Reference"), timeout: 25)
        waitFor(element("api-reference-view"), timeout: 25)
        add(screenshot("ipad-reference-page.png"))
        XCTAssertEqual(element("notebook-title").label, "API Reference", "the reference is the main view's")
        // Each tab nests buttons that repeat its label, so compare the count
        // rather than assert one; a second tab would double it.
        let stripMatches = tabStripButtons(containing: "API Reference").count

        // Another entry retargets that tab rather than stacking a second one,
        // and the index stays in the sidebar while the page shows.
        let other = app.buttons
            .containing(NSPredicate(format: "label CONTAINS 'jupyter.md'"))
            .firstMatch
        waitFor(other, timeout: 10).tap()
        XCTAssertTrue(element("reference-pages").exists, "the index stays in the sidebar")
        XCTAssertEqual(tabStripButtons(containing: "API Reference").count, stripMatches, "one reference tab")
    }

    /// The iPhone's reference (#1185): the list's API Reference row pushes the
    /// index, a pick pushes the page, and Back returns to the index. The
    /// screen is the main view's, as the rule from #1160 says.
    func testThePhoneReferenceIndexPushesAPageAndBackReturns() throws {
        try XCTSkipUnless(!isPad, "iPhone-only reference screen test")

        launchApp()
        let row = waitFor(element("phone-api-reference"), timeout: 45)
        for _ in 0..<6 where !row.isHittable {
            app.swipeUp()
        }
        row.tap()

        let filter = waitFor(element("reference-filter"), timeout: 20)
        waitFor(element("reference-pages"), timeout: 20)
        add(screenshot("iphone-reference-index.png"))
        filter.tap()
        filter.typeText("table")

        let entry = app.buttons
            .containing(NSPredicate(format: "label CONTAINS 'jupyter.table'"))
            .firstMatch
        waitFor(entry, timeout: 20).tap()

        waitFor(element("api-reference-view"), timeout: 30)
        XCTAssertTrue(
            app.navigationBars["API Reference"].waitForExistence(timeout: 20),
            "the page is titled API Reference"
        )
        add(screenshot("iphone-reference-page.png"))

        // The system back button, not a Done: the page is a pushed screen.
        let back = app.navigationBars["API Reference"].buttons.element(boundBy: 0)
        waitFor(back, timeout: 10).tap()
        waitFor(element("reference-pages"), timeout: 20)
        XCTAssertTrue(element("reference-filter").exists, "Back returned to the index")
        add(screenshot("iphone-reference-index-after-back.png"))
    }

    /// The tab strip's button whose label names `text`.
    private func tabStripButtons(containing text: String) -> XCUIElementQuery {
        element("ipad-tab-strip")
            .buttons
            .containing(NSPredicate(format: "label CONTAINS %@", text))
    }

    private func tabStripButton(containing text: String) -> XCUIElement {
        tabStripButtons(containing: text).firstMatch
    }

    private func screenshot(_ name: String) -> XCTAttachment {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        return attachment
    }
}
#endif
