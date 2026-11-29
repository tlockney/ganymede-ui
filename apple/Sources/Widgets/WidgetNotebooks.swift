import DeviceBridge
import Foundation

// Copies of notebooks opted in to headless widget background refresh (#494).
// The sandboxed widget extension cannot read notebooks at arbitrary disk
// locations, so Settings › Device › Notebook Widgets copies opted-in
// notebooks into the App Group's `Widgets/` folder, keyed by each original
// notebook's path (mirroring `ShareNotebooks`). That path also keys the
// shared permission ledger and `PublishedWidgets`, so kept "Always" grants
// carry over and published output updates the same widget identity.

/// One notebook copied into the App Group for widget background refresh.
struct WidgetNotebook: Codable, Equatable, Identifiable, Sendable {
    /// The copy's file name in the folder (`<uuid>.ipynb`).
    var id: String
    /// Display name, without `.ipynb`.
    var name: String
    /// The original notebook's standardized path, which keys the ledger and
    /// published widgets.
    var path: String
}

/// Notebooks available for opt-in widget background refresh: copies in one
/// folder (`AppGroup.container()/Widgets/`), listed in `notebooks.json`.
struct WidgetNotebooks: Sendable {
    let folder: URL

    /// The App Group's store, or nil when this build isn't entitled to it.
    static func shared() -> WidgetNotebooks? {
        AppGroup.container().map { WidgetNotebooks(folder: $0.appendingPathComponent("Widgets", isDirectory: true)) }
    }

    private var index: URL { folder.appendingPathComponent("notebooks.json") }

    func list() -> [WidgetNotebook] {
        guard let data = try? Data(contentsOf: index) else { return [] }
        return (try? JSONDecoder().decode([WidgetNotebook].self, from: data)) ?? []
    }

    /// The copy matching `path`, if one has been added.
    func entry(for path: String) -> WidgetNotebook? {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        return list().first { $0.path == path || $0.path == normalized }
    }

    /// Adds or refreshes the copy for `url`.
    @discardableResult
    func add(_ url: URL, name: String? = nil) throws -> WidgetNotebook {
        let path = url.standardizedFileURL.path
        var notebooks = list()
        let entry = notebooks.first { $0.path == path }
            ?? WidgetNotebook(
                id: "\(UUID().uuidString).ipynb",
                name: name ?? url.deletingPathExtension().lastPathComponent,
                path: path
            )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(contentsOf: url).write(to: folder.appendingPathComponent(entry.id), options: .atomic)
        notebooks.removeAll { $0.id == entry.id }
        notebooks.append(entry)
        try save(notebooks)
        return entry
    }

    /// Removes one copy by its copy `id`.
    func remove(_ id: String) throws {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id))
        try save(list().filter { $0.id != id })
    }

    /// Removes every copy for `notebook` (exact path or any notebook strictly
    /// inside a deleted folder with `/` boundary). Returns how many were removed.
    @discardableResult
    func remove(notebook path: String) throws -> Int {
        let current = list()
        var kept: [WidgetNotebook] = []
        var removed: [WidgetNotebook] = []
        for entry in current {
            if PublishedWidgets.path(entry.path, isAtOrUnder: path) {
                removed.append(entry)
            } else {
                kept.append(entry)
            }
        }
        guard !removed.isEmpty else { return 0 }
        for entry in removed {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(entry.id))
        }
        try save(kept)
        return removed.count
    }

    /// Moves every copy whose original path is `old` or strictly inside `old`
    /// as a folder to `new`. Returns how many entries moved.
    @discardableResult
    func move(from old: String, to new: String) throws -> Int {
        let current = list()
        var moved = 0
        let updated = current.map { entry -> WidgetNotebook in
            guard let target = PublishedWidgets.movedPath(entry.path, from: old, to: new) else { return entry }
            moved += 1
            let name = URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
            return WidgetNotebook(id: entry.id, name: name, path: target)
        }
        guard moved > 0 else { return 0 }
        try save(updated)
        return moved
    }

    /// Drops copies whose original absolute path no longer exists on disk.
    /// Returns how many copies were removed.
    @discardableResult
    func pruneMissing(fileExists: (String) -> Bool = PublishedWidgets.defaultFileExists) throws -> Int {
        let current = list()
        var kept: [WidgetNotebook] = []
        var removed: [WidgetNotebook] = []
        for entry in current {
            if entry.path.hasPrefix("/"), !fileExists(entry.path) {
                removed.append(entry)
            } else {
                kept.append(entry)
            }
        }
        guard !removed.isEmpty else { return 0 }
        for entry in removed {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(entry.id))
        }
        try save(kept)
        return removed.count
    }

    /// The copy's `.ipynb` data.
    func data(for notebook: WidgetNotebook) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(notebook.id))
    }

    /// The copy's `.ipynb` data for `path`, or nil when not copied.
    func data(forPath path: String) throws -> Data? {
        guard let entry = entry(for: path) else { return nil }
        return try data(for: entry)
    }

    private func save(_ notebooks: [WidgetNotebook]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sorted = notebooks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        try JSONEncoder().encode(sorted).write(to: index, options: .atomic)
    }
}
