import XCTest

/// Zen mode's layout save and restore, and when the status bar draws (#1173).
final class ZenModeTests: XCTestCase {
    private func snapshot(
        sidebar: Bool = false, inspector: Bool = false, panel: Bool = false,
        toolbar: Bool = false, filled: WindowArea? = nil
    ) -> ZenSnapshot {
        ZenSnapshot(
            sidebar: sidebar, inspector: inspector, panel: panel, toolbar: toolbar, filled: filled)
    }

    func testEverythingHiddenInZenComesBack() {
        let before = snapshot(sidebar: true, inspector: true, panel: true, toolbar: true)
        XCTAssertEqual(ZenMode.restored(from: before, now: snapshot()), before)
    }

    func testWhatWasHiddenBeforeStaysHidden() {
        let before = snapshot(sidebar: true, toolbar: true)
        let restored = ZenMode.restored(from: before, now: snapshot())
        XCTAssertTrue(restored.sidebar)
        XCTAssertFalse(restored.inspector)
        XCTAssertFalse(restored.panel)
        XCTAssertTrue(restored.toolbar)
    }

    func testEachFlagIsNowOrBefore() {
        // Every way the four flags can be before and now (256).
        for bits in 0..<256 {
            func bit(_ n: Int) -> Bool { bits & (1 << n) != 0 }
            let before = snapshot(
                sidebar: bit(0), inspector: bit(1), panel: bit(2), toolbar: bit(3))
            let now = snapshot(sidebar: bit(4), inspector: bit(5), panel: bit(6), toolbar: bit(7))
            let restored = ZenMode.restored(from: before, now: now)
            XCTAssertEqual(restored.sidebar, bit(0) || bit(4))
            XCTAssertEqual(restored.inspector, bit(1) || bit(5))
            XCTAssertEqual(restored.panel, bit(2) || bit(6))
            XCTAssertEqual(restored.toolbar, bit(3) || bit(7))
        }
    }

    func testAPanelOpenedDuringZenStaysOpen() {
        let before = snapshot(sidebar: true, inspector: false, panel: false, toolbar: true)
        let during = snapshot(panel: true)
        let restored = ZenMode.restored(from: before, now: during)
        XCTAssertTrue(restored.panel, "opened during Zen mode, it stays")
        XCTAssertTrue(restored.sidebar)
        XCTAssertTrue(restored.toolbar)
        XCTAssertFalse(restored.inspector)
    }

    func testTheFillFromBeforeComesBack() {
        let before = snapshot(sidebar: true, panel: true, toolbar: true, filled: .notebook)
        let restored = ZenMode.restored(from: before, now: snapshot())
        XCTAssertEqual(restored.filled, .notebook)
        XCTAssertTrue(restored.panel, "the panel the fill folded away is still shown")
    }

    func testNoFillStaysNoFill() {
        XCTAssertNil(ZenMode.restored(from: snapshot(sidebar: true), now: snapshot()).filled)
    }

    func testAFillDuringZenWins() {
        let before = snapshot(sidebar: true, filled: .notebook)
        let during = snapshot(panel: true, filled: .panel)
        XCTAssertEqual(ZenMode.restored(from: before, now: during).filled, .panel)
        // With none before it, too.
        XCTAssertEqual(
            ZenMode.restored(from: snapshot(sidebar: true), now: during).filled, .panel)
    }

    func testSnapshotJSONRoundTrip() throws {
        let fills: [WindowArea?] = [nil, .notebook, .panel, .inspector]
        for filled in fills {
            let original = snapshot(
                sidebar: true, inspector: false, panel: true, toolbar: false, filled: filled)
            let json = original.encoded()
            XCTAssertFalse(json.isEmpty, "stored text is how a window knows it is in Zen mode")
            XCTAssertEqual(ZenSnapshot(stored: json), original)
        }
    }

    func testNothingStoredIsNotZen() {
        XCTAssertNil(ZenSnapshot(stored: ""))
        XCTAssertNil(ZenSnapshot(stored: "not json"))
    }

    func testStatusBarTruthTable() {
        for preference in [true, false] {
            for zen in [true, false] {
                for hideInZen in [true, false] {
                    let expected = preference && !(zen && hideInZen)
                    XCTAssertEqual(
                        ZenMode.showsStatusBar(
                            preference: preference, zen: zen, hideInZen: hideInZen),
                        expected,
                        "preference \(preference), zen \(zen), hide in zen \(hideInZen)")
                }
            }
        }
        // The cases a person sees.
        XCTAssertTrue(ZenMode.showsStatusBar(preference: true, zen: false, hideInZen: true))
        XCTAssertFalse(ZenMode.showsStatusBar(preference: true, zen: true, hideInZen: true))
        XCTAssertTrue(ZenMode.showsStatusBar(preference: true, zen: true, hideInZen: false))
        XCTAssertFalse(ZenMode.showsStatusBar(preference: false, zen: true, hideInZen: false))
    }

    func testMenuTitlesFollowTheState() {
        XCTAssertEqual(ZenMenu.zenTitle(inZen: false), "Enter Zen Mode")
        XCTAssertEqual(ZenMenu.zenTitle(inZen: true), "Exit Zen Mode")
        XCTAssertEqual(ZenMenu.toolbarTitle(shown: true), "Hide Toolbar")
        XCTAssertEqual(ZenMenu.toolbarTitle(shown: false), "Show Toolbar")
    }
}
