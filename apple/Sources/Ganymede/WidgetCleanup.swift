import DeviceBridge
import Foundation

/// Keeps published notebook widgets (`UserDefaultsWidgetStore`) and opt-in
/// background-refresh copies (`WidgetNotebooks`) in sync when local notebooks
/// or folders are deleted, renamed, or disappear outside the app (#494).
@MainActor
enum WidgetCleanup {
    /// Removes published widgets and background-refresh copies for a deleted
    /// or trashed local file or folder URL. Also checks `resolvedPath` (the
    /// parent-symlink-resolved spelling captured before deletion, e.g.
    /// `/private/var/...` vs `/var/...`).
    @discardableResult
    static func notebookDeleted(
        at url: URL,
        resolvedPath: String? = nil,
        store: WidgetStore? = nil,
        copies: WidgetNotebooks? = nil
    ) -> Int {
        guard url.isFileURL else { return 0 }
        let paths = pathSpellings(url: url, resolvedPath: resolvedPath)
        var removed = 0
        if let resolvedStore = store ?? defaultStore() {
            let published = PublishedWidgets(store: resolvedStore)
            for path in paths {
                removed += published.remove(notebook: path)
            }
        }
        if let resolvedCopies = copies ?? WidgetNotebooks.shared() {
            for path in paths {
                _ = try? resolvedCopies.remove(notebook: path)
            }
        }
        return removed
    }

    /// Removes published widgets and background-refresh copies for a path
    /// string (e.g. from `kernelRelay`).
    @discardableResult
    static func notebookDeleted(
        path: String,
        store: WidgetStore? = nil,
        copies: WidgetNotebooks? = nil
    ) -> Int {
        guard !path.isEmpty else { return 0 }
        var removed = 0
        if let resolvedStore = store ?? defaultStore() {
            removed += PublishedWidgets(store: resolvedStore).remove(notebook: path)
        }
        if let resolvedCopies = copies ?? WidgetNotebooks.shared() {
            _ = try? resolvedCopies.remove(notebook: path)
        }
        return removed
    }

    /// Moves published widgets and background-refresh copies when a local
    /// notebook or folder is renamed or moved.
    @discardableResult
    static func notebookMoved(
        from oldURL: URL,
        to newURL: URL,
        oldResolvedPath: String? = nil,
        store: WidgetStore? = nil,
        copies: WidgetNotebooks? = nil
    ) -> Int {
        guard oldURL.isFileURL, newURL.isFileURL else { return 0 }
        let oldStd = oldURL.standardizedFileURL.path
        let newStd = newURL.standardizedFileURL.path
        let newResolved = Self.parentResolvedPath(for: newURL)
        var pairs: [(String, String)] = [(oldStd, newStd)]
        if let oldResolved = oldResolvedPath, oldResolved != oldStd {
            pairs.append((oldResolved, newResolved))
        }
        var moved = 0
        if let resolvedStore = store ?? defaultStore() {
            let published = PublishedWidgets(store: resolvedStore)
            for (old, new) in pairs {
                moved += published.move(from: old, to: new)
            }
        }
        if let resolvedCopies = copies ?? WidgetNotebooks.shared() {
            for (old, new) in pairs {
                _ = try? resolvedCopies.move(from: old, to: new)
            }
        }
        return moved
    }

    /// Moves only App Group background-refresh copies (used when `DeviceBridge`
    /// already moved `PublishedWidgets`).
    @discardableResult
    static func copiesMoved(
        from old: String,
        to new: String,
        copies: WidgetNotebooks? = nil
    ) -> Int {
        guard !old.isEmpty, !new.isEmpty, old != new,
              let resolvedCopies = copies ?? WidgetNotebooks.shared()
        else { return 0 }
        return (try? resolvedCopies.move(from: old, to: new)) ?? 0
    }

    /// Removes only App Group background-refresh copies (used when
    /// `DeviceBridge` already removed `PublishedWidgets`).
    @discardableResult
    static func copiesDeleted(
        path: String,
        copies: WidgetNotebooks? = nil
    ) -> Int {
        guard !path.isEmpty, let resolvedCopies = copies ?? WidgetNotebooks.shared() else { return 0 }
        return (try? resolvedCopies.remove(notebook: path)) ?? 0
    }

    /// Prunes published widget entries and background-refresh copies whose
    /// absolute path no longer exists on disk (e.g. deleted in Finder,
    /// Terminal, or git).
    @discardableResult
    static func pruneMissing(
        store: WidgetStore? = nil,
        copies: WidgetNotebooks? = nil,
        fileExists: (String) -> Bool = PublishedWidgets.defaultFileExists
    ) -> Int {
        var removed = 0
        if let resolvedStore = store ?? defaultStore() {
            removed += PublishedWidgets(store: resolvedStore).pruneMissing(fileExists: fileExists)
        }
        if let resolvedCopies = copies ?? WidgetNotebooks.shared() {
            _ = try? resolvedCopies.pruneMissing(fileExists: fileExists)
        }
        return removed
    }

    static func defaultStore() -> WidgetStore? {
        guard let group = AppGroup.defaults() else { return nil }
        return UserDefaultsWidgetStore(defaults: group, widgetKind: AppGroup.widgetKind)
    }

    /// Resolves symlinks on the parent directory (e.g. `/var` -> `/private/var`)
    /// without following a leaf symlink onto its target file.
    nonisolated static func parentResolvedPath(for url: URL) -> String {
        let std = url.standardizedFileURL
        guard std.path != "/" else { return "/" }
        return std.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .appendingPathComponent(std.lastPathComponent)
            .standardizedFileURL
            .path
    }

    private static func pathSpellings(url: URL, resolvedPath: String?) -> [String] {
        let std = url.standardizedFileURL.path
        let resolved = resolvedPath ?? Self.parentResolvedPath(for: url)
        return resolved == std ? [std] : [std, resolved]
    }
}
