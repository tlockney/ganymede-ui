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

/// The View commands the app hands its page's palette (#1166), each doing
/// what the window's own View item does.
enum AppCommandList {
    static func items(
        sidebarShown: Bool,
        inspectorShown: Bool,
        inspectorAvailable: Bool
    ) -> [AppCommandItem] {
        [
            AppCommandItem(
                id: "toggle-sidebar",
                label: sidebarShown ? "Hide Sidebar" : "Show Sidebar",
                group: "View",
                keys: "⌃⌘S",
                enabled: true
            ),
            AppCommandItem(
                id: "toggle-inspector",
                label: inspectorShown ? "Hide Inspector" : "Show Inspector",
                group: "View",
                keys: "⌥⌘0",
                // Only a tab with a notebook has one, as `InspectorCommands`
                // disables its item (#729).
                enabled: inspectorAvailable
            ),
        ]
    }

    /// The `app-commands` command's argument: `items` as JSON.
    static func json(_ items: [AppCommandItem]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(items) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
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
    /// The area filling the window, if any.
    var filled: WindowArea?
    /// Whether the inspector shows, and whether this tab has one.
    var inspectorShown: Bool
    var inspectorAvailable: Bool
}
