import Foundation

/// A command the app's menus own, listed in the page's command palette
/// (#1166): the app sends a JSON array of them with its `app-commands`
/// command, and the page runs one by its `id` through its `appCommand`
/// handler.
struct AppCommandItem: Encodable, Equatable {
    /// The page command's id, as `toggle-sidebar` and `toggle-inspector`.
    let id: String
    /// What the menu would say now: `Hide Sidebar` or `Show Sidebar`.
    let label: String
    /// The palette group: `View`.
    let group: String
    /// The menu's key as the menu writes it, `⌃⌘S`; `""` for none.
    let keys: String
    let enabled: Bool
}

/// The View commands the app hands its page's palette (#1166, #1173), each doing
/// what the window's own View item does.
enum AppCommandList {
    static func items(
        sidebarShown: Bool,
        sidebarAvailable: Bool,
        inspectorShown: Bool,
        inspectorAvailable: Bool,
        zen: Bool,
        toolbarShown: Bool
    ) -> [AppCommandItem] {
        var items: [AppCommandItem] = []
        // A compact iPad collapses the split view to one stack that shows
        // the sidebar's list, so its sidebar has no Show or Hide there (#1166).
        if sidebarAvailable {
            items.append(
                AppCommandItem(
                    id: "toggle-sidebar",
                    label: sidebarShown ? "Hide Sidebar" : "Show Sidebar",
                    group: "View",
                    keys: "⌃⌘S",
                    enabled: true
                )
            )
        }
        items.append(
            AppCommandItem(
                id: "toggle-inspector",
                label: inspectorShown ? "Hide Inspector" : "Show Inspector",
                group: "View",
                keys: "⌥⌘0",
                // Only a tab with a notebook has one, as `InspectorCommands`
                // disables its item (#729).
                enabled: inspectorAvailable
            )
        )
        // Zen mode and the toolbar are the window's, on every tab (#1173).
        items.append(
            AppCommandItem(
                id: ZenMenu.zenID,
                label: ZenMenu.zenTitle(inZen: zen),
                group: "View",
                keys: ZenMenu.zenKeys,
                enabled: true
            )
        )
        items.append(
            AppCommandItem(
                id: ZenMenu.toolbarID,
                label: ZenMenu.toolbarTitle(shown: toolbarShown),
                group: "View",
                keys: ZenMenu.toolbarKeys,
                enabled: true
            )
        )
        return items
    }

    /// The `app-commands` command's argument: `items` as JSON.
    static func json(_ items: [AppCommandItem]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(items) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// What showing the sidebar from the palette does (#1166), from whether it
/// shows and whether a filled area folds it away.
enum SidebarToggleAction: Equatable {
    /// A filled area folds the sidebar away: restore the layout, then show it.
    case restoreAndShow
    /// It shows without a fill: hide it.
    case hide
    /// It is hidden or folded: show it, restoring the layout if a fill folds it.
    case show
}

enum SidebarToggle {
    /// The action for the palette's Show/Hide Sidebar, as the Mac and iPad
    /// windows' own sidebar toggles do it.
    static func action(shown: Bool, foldedByFill: Bool) -> SidebarToggleAction {
        if foldedByFill { return .restoreAndShow }
        return shown ? .hide : .show
    }
}

/// What the app's commands in the page's palette depend on (#1166): the
/// window sends its active page a new list whenever any of it changes.
struct AppCommandState: Equatable {
    /// The active tab.
    var page: UUID?
    /// Whether its page has posted its state: a freshly loaded page has none,
    /// and gets the list when it first does.
    var ready: Bool
    /// Whether the sidebar shows, which a filled area may fold away.
    var sidebarShown: Bool
    /// Whether this window has a sidebar to show: the Mac always, the iPad
    /// only when its split view has a column.
    var sidebarAvailable: Bool
    /// The area filling the window, if any.
    var filled: WindowArea?
    /// Whether the inspector shows, and whether this tab has one.
    var inspectorShown: Bool
    var inspectorAvailable: Bool
    /// Whether the window is in Zen mode, and whether its toolbar shows (#1173).
    var zen: Bool
    var toolbarShown: Bool
}

/// The iPad menu's titles that the menu and the palette both say (#1167), so
/// the two can't drift. The iPad's Fill Screen is not the Mac's Fill Window.
enum IPadMenuTitle {
    static let newTab = "New Tab"
    static let closeTab = "Close Tab"
    static let nextTab = "Select Next Tab"
    static let previousTab = "Select Previous Tab"
    static let fillScreen = "Fill Screen"
    static let restoreLayout = FillWindowTitle.restore
}

/// What the iPad menu's commands in the page's palette depend on (#1167); a
/// change resends the list.
struct IPadMenuState: Equatable {
    /// Whether the bottom panel shows.
    var panelShown: Bool
    /// Whether an area fills the window (`workspaceLayout.filled != nil`).
    var filled: Bool
    /// Whether the scene has iPad tabs, so New Tab, Close Tab and the tab
    /// cycling exist (`iPadTabCommands` is published).
    var hasTabs: Bool
    var canClose: Bool
    var canCycle: Bool
    /// Whether Help › API Reference can open (not under a full-screen cover).
    var apiReferenceAvailable: Bool
}

/// The iPad menu's commands that the page's palette doesn't list itself
/// (#1167), with the menu's titles and keys, in the Mac's `menu:` ids. Left
/// out: what the page lists (New Notebook, Save, journal, the Cell and
/// Kernel menus, Find, New DuckDB Console), and the sidebar, inspector,
/// Zen and toolbar rows (`AppCommandList`).
enum IPadMenuCommands {
    static func items(_ s: IPadMenuState) -> [AppCommandItem] {
        var items: [AppCommandItem] = []
        if s.hasTabs {
            items += [
                AppCommandItem(
                    id: "menu:new-tab", label: IPadMenuTitle.newTab, group: "Window",
                    keys: "⌘T", enabled: true),
                AppCommandItem(
                    id: "menu:close-tab", label: IPadMenuTitle.closeTab, group: "Window",
                    keys: "⌘W", enabled: s.canClose),
                AppCommandItem(
                    id: "menu:next-tab", label: IPadMenuTitle.nextTab, group: "Window",
                    keys: "⌃⇥", enabled: s.canCycle),
                AppCommandItem(
                    id: "menu:previous-tab", label: IPadMenuTitle.previousTab, group: "Window",
                    keys: "⌃⇧⇥", enabled: s.canCycle),
            ]
        }
        items += [
            AppCommandItem(
                id: "menu:terminal-panel",
                label: ToolbarMenu.terminalPanelTitle(shown: s.panelShown), group: "View",
                keys: "⌃`", enabled: true),
            AppCommandItem(
                id: "menu:fill-window",
                label: s.filled ? IPadMenuTitle.restoreLayout : IPadMenuTitle.fillScreen,
                group: "View", keys: "", enabled: true),
            AppCommandItem(
                id: "menu:code-font-bigger", label: CodeFontMenuTitle.bigger, group: "View",
                keys: "⌘+", enabled: true),
            AppCommandItem(
                id: "menu:code-font-smaller", label: CodeFontMenuTitle.smaller, group: "View",
                keys: "⌘-", enabled: true),
            AppCommandItem(
                id: "menu:code-font-actual-size", label: CodeFontMenuTitle.actualSize,
                group: "View", keys: "⌘0", enabled: true),
            AppCommandItem(
                id: "menu:api-reference", label: APIReferenceResources.title, group: "Help",
                keys: "", enabled: s.apiReferenceAvailable),
        ]
        return items
    }
}
