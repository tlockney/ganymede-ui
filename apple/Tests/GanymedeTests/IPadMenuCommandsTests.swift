import XCTest

/// The iPad menu's commands in the page's palette (#1167).
final class IPadMenuCommandsTests: XCTestCase {
    private func state(
        panelShown: Bool = false,
        filled: Bool = false,
        hasTabs: Bool = true,
        canClose: Bool = true,
        canCycle: Bool = true,
        apiReferenceAvailable: Bool = true
    ) -> IPadMenuState {
        IPadMenuState(
            panelShown: panelShown, filled: filled, hasTabs: hasTabs, canClose: canClose,
            canCycle: canCycle,
            apiReferenceAvailable: apiReferenceAvailable)
    }

    private func item(_ id: String, _ s: IPadMenuState) -> AppCommandItem? {
        IPadMenuCommands.items(s).first { $0.id == id }
    }

    func testRowsAndOrderWithTabs() {
        XCTAssertEqual(
            IPadMenuCommands.items(state()).map(\.id),
            [
                "menu:new-tab", "menu:close-tab", "menu:next-tab", "menu:previous-tab",
                "menu:terminal-panel", "menu:fill-window",
                "menu:code-font-bigger", "menu:code-font-smaller", "menu:code-font-actual-size",
                "menu:api-reference",
            ])
    }

    func testRowsWithoutTabsLeaveOutTheTabRows() {
        XCTAssertEqual(
            IPadMenuCommands.items(state(hasTabs: false)).map(\.id),
            [
                "menu:terminal-panel", "menu:fill-window", "menu:code-font-bigger",
                "menu:code-font-smaller", "menu:code-font-actual-size", "menu:api-reference",
            ])
    }

    func testLabelsFollowThePanelAndTheFill() {
        XCTAssertEqual(item("menu:terminal-panel", state(panelShown: false))?.label, "Show Terminal Panel")
        XCTAssertEqual(item("menu:terminal-panel", state(panelShown: true))?.label, "Hide Terminal Panel")
        XCTAssertEqual(item("menu:fill-window", state(filled: false))?.label, "Fill Screen")
        XCTAssertEqual(item("menu:fill-window", state(filled: true))?.label, "Restore Layout")
    }

    func testLabelsAndGroups() {
        let s = state()
        XCTAssertEqual(item("menu:new-tab", s)?.label, "New Tab")
        XCTAssertEqual(item("menu:close-tab", s)?.label, "Close Tab")
        XCTAssertEqual(item("menu:next-tab", s)?.label, "Select Next Tab")
        XCTAssertEqual(item("menu:previous-tab", s)?.label, "Select Previous Tab")
        XCTAssertEqual(item("menu:code-font-bigger", s)?.label, CodeFontMenuTitle.bigger)
        XCTAssertEqual(item("menu:code-font-smaller", s)?.label, CodeFontMenuTitle.smaller)
        XCTAssertEqual(item("menu:code-font-actual-size", s)?.label, CodeFontMenuTitle.actualSize)
        XCTAssertEqual(item("menu:api-reference", s)?.label, "API Reference")
        for id in ["menu:new-tab", "menu:close-tab", "menu:next-tab", "menu:previous-tab"] {
            XCTAssertEqual(item(id, s)?.group, "Window", id)
        }
        for id in [
            "menu:terminal-panel", "menu:fill-window", "menu:code-font-bigger",
            "menu:code-font-smaller", "menu:code-font-actual-size",
        ] {
            XCTAssertEqual(item(id, s)?.group, "View", id)
        }
        XCTAssertEqual(item("menu:api-reference", s)?.group, "Help")
    }

    func testEnabledFollowsTheState() {
        let on = state()
        XCTAssertTrue(IPadMenuCommands.items(on).allSatisfy(\.enabled))

        let off = state(canClose: false, canCycle: false, apiReferenceAvailable: false)
        XCTAssertTrue(item("menu:new-tab", off)?.enabled == true)
        XCTAssertEqual(item("menu:close-tab", off)?.enabled, false)
        XCTAssertEqual(item("menu:next-tab", off)?.enabled, false)
        XCTAssertEqual(item("menu:previous-tab", off)?.enabled, false)
        XCTAssertEqual(item("menu:api-reference", off)?.enabled, false)
        XCTAssertEqual(item("menu:terminal-panel", off)?.enabled, true)
        XCTAssertEqual(item("menu:fill-window", off)?.enabled, true)
        XCTAssertEqual(item("menu:code-font-bigger", off)?.enabled, true)

        // Each flag affects only its own rows.
        XCTAssertEqual(item("menu:close-tab", state(canClose: false))?.enabled, false)
        XCTAssertEqual(item("menu:next-tab", state(canClose: false))?.enabled, true)
        XCTAssertEqual(item("menu:next-tab", state(canCycle: false))?.enabled, false)
        XCTAssertEqual(item("menu:close-tab", state(canCycle: false))?.enabled, true)
        XCTAssertEqual(item("menu:api-reference", state(apiReferenceAvailable: false))?.enabled, false)
    }

    func testKeys() {
        let s = state()
        XCTAssertEqual(item("menu:new-tab", s)?.keys, "⌘T")
        XCTAssertEqual(item("menu:close-tab", s)?.keys, "⌘W")
        XCTAssertEqual(item("menu:next-tab", s)?.keys, "⌃⇥")
        XCTAssertEqual(item("menu:previous-tab", s)?.keys, "⌃⇧⇥")
        XCTAssertEqual(item("menu:terminal-panel", s)?.keys, "⌃`")
        XCTAssertEqual(item("menu:fill-window", s)?.keys, "")
        XCTAssertEqual(item("menu:code-font-bigger", s)?.keys, "⌘+")
        XCTAssertEqual(item("menu:code-font-smaller", s)?.keys, "⌘-")
        XCTAssertEqual(item("menu:code-font-actual-size", s)?.keys, "⌘0")
        XCTAssertEqual(item("menu:api-reference", s)?.keys, "")
    }

    func testIDsAreUniqueMenuIDs() {
        for s in [state(), state(hasTabs: false)] {
            let ids = IPadMenuCommands.items(s).map(\.id)
            XCTAssertEqual(Set(ids).count, ids.count)
            XCTAssertTrue(ids.allSatisfy { $0.hasPrefix("menu:") })
        }
    }

    func testIDsDoNotRepeatTheViewCommands() {
        let view = AppCommandList.items(
            sidebarShown: true, sidebarAvailable: true, inspectorShown: true,
            inspectorAvailable: true, zen: false, toolbarShown: true
        ).map(\.id)
        let ids = Set(IPadMenuCommands.items(state()).map(\.id))
        XCTAssertTrue(ids.isDisjoint(with: view))
    }

    #if os(macOS)
    /// One id per command: a command the Mac menu also has uses its id.
    func testSharedIDsAreInTheMacTable() {
        let mac = Set(MenuCommandTable.entries.map(\.id))
        for id in IPadMenuCommands.items(state()).map(\.id) {
            XCTAssertTrue(mac.contains(id), id)
        }
    }

    func testTitlesMatchTheMacTableWhereTheCommandIsTheSame() {
        for row in IPadMenuCommands.items(state(panelShown: true, filled: true)) {
            guard let entry = MenuCommandTable.entries.first(where: { $0.id == row.id }) else { continue }
            // The iPad says Fill Screen where the Mac says Fill Window, and
            // the Mac's tab items have their own titles.
            if ["menu:fill-window", "menu:close-tab"].contains(row.id) { continue }
            XCTAssertTrue(entry.titles.contains(row.label), row.id)
        }
    }
    #endif
}
