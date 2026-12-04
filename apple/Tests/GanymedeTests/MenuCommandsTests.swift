#if os(macOS)
import AppKit
import XCTest

/// The Mac's menu commands in the page's palette (#1167): read from the menu
/// bar, so each row says what its menu item says and runs it.
@MainActor
final class MenuCommandsTests: XCTestCase {
    /// The target of the test menu items' actions.
    private final class Target: NSObject {
        var fired: [String] = []
        @objc func newTab(_ sender: Any?) { fired.append("New Tab") }
        @objc func closeTab(_ sender: Any?) { fired.append("Close") }
        @objc func showAllTabs(_ sender: Any?) { fired.append("Show All Tabs") }
        @objc func mergeAllWindows(_ sender: Any?) { fired.append("Merge All Windows") }
        @objc func openFolder(_ sender: Any?) { fired.append("Open Folder…") }
    }

    private let target = Target()

    private func item(
        _ title: String,
        _ action: Selector?,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = .command,
        enabled: Bool = true,
        hidden: Bool = false
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        item.isEnabled = enabled
        item.isHidden = hidden
        return item
    }

    /// A menu bar: File with New Tab, a disabled Close, a hidden Open…, and
    /// a submenu holding Open Folder…; Window with a toggle and Merge All
    /// Windows.
    private func menuBar(showAllTabsTitle: String = "Show All Tabs") -> NSMenu {
        let bar = NSMenu(title: "")
        bar.autoenablesItems = false

        let file = NSMenu(title: "File")
        file.autoenablesItems = false
        file.addItem(item("New Tab", #selector(Target.newTab), key: "t"))
        file.addItem(item("Close", #selector(Target.closeTab), key: "w", enabled: false))
        file.addItem(item("Open…", nil, key: "o", hidden: true))
        let recent = NSMenu(title: "Open Recent")
        recent.autoenablesItems = false
        recent.addItem(item("Open Folder…", #selector(Target.openFolder), key: "o", modifiers: [.command, .shift]))
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentItem.submenu = recent
        file.addItem(recentItem)
        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        fileItem.submenu = file
        bar.addItem(fileItem)

        let window = NSMenu(title: "Window")
        window.autoenablesItems = false
        window.addItem(item(showAllTabsTitle, #selector(Target.showAllTabs), key: "\\", modifiers: [.command, .shift]))
        window.addItem(item("Merge All Windows", #selector(Target.mergeAllWindows)))
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        windowItem.submenu = window
        bar.addItem(windowItem)
        return bar
    }

    func testItemsHaveLabelsGroupsKeysAndState() {
        let items = MenuCommands.items(in: menuBar())
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        XCTAssertEqual(
            byID["menu:new-tab"],
            AppCommandItem(id: "menu:new-tab", label: "New Tab", group: "Window", keys: "⌘T", enabled: true))
        // A disabled item is listed, disabled.
        XCTAssertEqual(
            byID["menu:close-tab"],
            AppCommandItem(id: "menu:close-tab", label: "Close", group: "Window", keys: "⌘W", enabled: false))
        // In a submenu.
        XCTAssertEqual(
            byID["menu:open-folder"],
            AppCommandItem(id: "menu:open-folder", label: "Open Folder…", group: "File", keys: "⇧⌘O", enabled: true))
        XCTAssertEqual(byID["menu:show-all-tabs"]?.keys, "⇧⌘\\")
        XCTAssertEqual(byID["menu:merge-all-windows"]?.keys, "⌘")
    }

    func testAToggleSaysWhatItSaysNow() {
        XCTAssertEqual(
            MenuCommands.items(in: menuBar(showAllTabsTitle: "Hide All Tabs"))
                .first { $0.id == "menu:show-all-tabs" }?.label,
            "Hide All Tabs")
    }

    func testMissingAndHiddenItemsAreSkipped() {
        let ids = MenuCommands.items(in: menuBar()).map(\.id)
        // Hidden.
        XCTAssertFalse(ids.contains("menu:open"))
        // Not in the menus at all.
        XCTAssertFalse(ids.contains("menu:new-terminal"))
        XCTAssertFalse(ids.contains("menu:api-reference"))
        XCTAssertEqual(
            ids,
            ["menu:new-tab", "menu:close-tab", "menu:show-all-tabs", "menu:merge-all-windows", "menu:open-folder"])
    }

    func testAnEmptyMenuBarHasNoItems() {
        XCTAssertEqual(MenuCommands.items(in: NSMenu(title: "")), [])
    }

    func testKeys() {
        func keys(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> String {
            MenuCommands.keys(for: item("X", nil, key: key, modifiers: modifiers))
        }
        XCTAssertEqual(keys("s", [.control, .command]), "⌃⌘S")
        XCTAssertEqual(keys("0", [.option, .command]), "⌥⌘0")
        XCTAssertEqual(keys("\r", [.shift, .command]), "⇧⌘↩")
        XCTAssertEqual(keys("\t", [.control]), "⌃⇥")
        XCTAssertEqual(keys("\\", [.shift, .command]), "⇧⌘\\")
        XCTAssertEqual(keys("\u{1b}", []), "⎋")
        XCTAssertEqual(keys("`", [.control]), "⌃`")
        XCTAssertEqual(keys("/", [.command]), "⌘/")
        XCTAssertEqual(keys(String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command]), "⌘↑")
        XCTAssertEqual(keys(String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.option]), "⌥←")
        // The order is ⌃⌥⇧⌘ whatever the mask's.
        XCTAssertEqual(keys("a", [.command, .shift, .option, .control]), "⌃⌥⇧⌘A")
        // A capital letter is typed with ⇧.
        XCTAssertEqual(keys("S", [.command]), "⇧⌘S")
        XCTAssertEqual(keys("S", [.command, .shift]), "⇧⌘S")
        XCTAssertEqual(MenuCommands.keys(for: item("X", nil)), "")
    }

    func testRunFiresAnEnabledItem() {
        let bar = menuBar()
        XCTAssertTrue(MenuCommands.run(id: "menu:new-tab", in: bar))
        XCTAssertTrue(MenuCommands.run(id: "menu:open-folder", in: bar))
        XCTAssertEqual(target.fired, ["New Tab", "Open Folder…"])
    }

    func testRunDoesNotFireADisabledMissingOrUnknownItem() {
        let bar = menuBar()
        XCTAssertFalse(MenuCommands.run(id: "menu:close-tab", in: bar))
        XCTAssertFalse(MenuCommands.run(id: "menu:new-terminal", in: bar))
        XCTAssertFalse(MenuCommands.run(id: "menu:nope", in: bar))
        XCTAssertFalse(MenuCommands.run(id: "toggle-sidebar", in: bar))
        XCTAssertEqual(target.fired, [])
    }

    func testTheTableHasUniqueMenuIDs() {
        let ids = MenuCommandTable.entries.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.allSatisfy { $0.hasPrefix("menu:") })
        XCTAssertTrue(MenuCommandTable.entries.allSatisfy { !$0.titles.isEmpty })
    }
}
#endif
