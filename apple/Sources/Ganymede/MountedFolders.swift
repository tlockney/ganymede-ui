import DeviceBridge
import Foundation

/// One folder listed in the iPad and iPhone sidebar (#465): the app's own
/// Documents folder (`Ganymede`, always present and never removable) or a
/// user-picked folder backed by a persisted security-scoped bookmark.
struct FolderMount: Identifiable, Equatable, Sendable {
    let id: UUID
    /// Virtual mount name as registered on the multi-root server (`<name>` in
    /// `/api/contents/<name>/...`).
    let name: String
    /// Local filesystem URL of the mounted directory, or `nil` when a saved
    /// bookmark couldn't be resolved or accessed at launch.
    let url: URL?
    /// True for the app's own container folder (`On My iPhone/iPad › Ganymede`).
    let isAppFolder: Bool
    /// Human-readable reason when a saved folder isn't currently mounted.
    var unavailableReason: String? = nil

    var isAvailable: Bool { url != nil }
}

/// Pure multi-root mount table translating between virtual server API paths
/// (`<mount>` or `<mount>/<rel>`) and local filesystem URLs (#465).
///
/// Enforces strict per-mount containment: traversal segments (`..`), NUL bytes,
/// backslashes, unknown mount names, and symlinks escaping a mount (even into
/// a sibling mount) are rejected and return `nil`.
struct MountTable: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let name: String
        let url: URL
    }

    let entries: [Entry]

    init(_ entries: [Entry] = []) {
        self.entries = entries
    }

    init(folders: [FolderMount]) {
        entries = folders.compactMap { mount in
            mount.url.map { Entry(name: mount.name, url: $0) }
        }
    }

    var isEmpty: Bool { entries.isEmpty }
    var primary: Entry? { entries.first }

    func entry(named name: String) -> Entry? {
        entries.first { $0.name == name }
    }

    func entry(namedCaseInsensitive name: String) -> Entry? {
        let target = name.lowercased()
        return entries.first { $0.name.lowercased() == target }
    }

    /// Resolves a virtual server API path (`<mount>` or `<mount>/<rel>`) to a
    /// local file URL strictly contained within that mount's root. Returns
    /// `nil` for empty paths, unknown mounts, traversal/invalid segments, or
    /// symlinks that escape the mount's canonical directory.
    func fileURL(for virtualPath: String) -> URL? {
        guard !virtualPath.isEmpty,
              !virtualPath.contains("\0"),
              !virtualPath.contains("\\"),
              !virtualPath.hasPrefix("/")
        else { return nil }

        let trimmed = virtualPath.hasSuffix("/") ? String(virtualPath.dropLast()) : virtualPath
        guard !trimmed.isEmpty else { return nil }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let mountName = segments.first,
              !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              let entry = entry(named: mountName)
        else { return nil }

        let base = entry.url.standardizedFileURL
        let candidate = segments.dropFirst().reduce(base) { partial, component in
            partial.appendingPathComponent(component, isDirectory: false)
        }.standardizedFileURL

        let resolvedRoot = AppURL.resolvedURL(base).path
        let resolvedCandidate = AppURL.resolvedURL(candidate).path
        guard AppURL.contains(base: resolvedRoot, resolvedCandidate) else { return nil }
        return candidate
    }

    /// Maps a local filesystem URL inside an active mount to its virtual API
    /// path (`<mount>` or `<mount>/<rel>`). Returns `nil` for any file outside
    /// all active mounts (including via symlinks).
    func virtualPath(for fileURL: URL) -> String? {
        let resolvedFile = AppURL.resolvedURL(fileURL).path
        // Pick the most specific matching mount defensively.
        var best: (entry: Entry, rootPath: String)?
        for entry in entries {
            let rootPath = AppURL.resolvedURL(entry.url).path
            guard AppURL.contains(base: rootPath, resolvedFile) else { continue }
            if best == nil || rootPath.count > best!.rootPath.count {
                best = (entry, rootPath)
            }
        }
        guard let best else { return nil }
        if resolvedFile == best.rootPath {
            return best.entry.name
        }
        let prefix = best.rootPath.hasSuffix("/") ? best.rootPath : best.rootPath + "/"
        let relative = String(resolvedFile.dropFirst(prefix.count))
        return "\(best.entry.name)/\(relative)"
    }

    /// Resolves a notebook path for the permission ledger (`AppKernels` /
    /// `KernelHost`) strictly inside one of the active mounts:
    /// - A virtual API path (`<mount>/<rel>`) maps to its local path under the
    ///   mount's given URL (matching `fileURL(for:)`).
    /// - An absolute OS path (such as `JPY_SESSION_NAME`, which the server
    ///   builds from each mount's canonical path) is verified to stay inside
    ///   an active mount and rewritten from the mount's canonical prefix back
    ///   onto its given URL prefix (so `/private/var/…` and `/var/…` agree).
    /// Returns `nil` for any path outside all active mounts or escaping via
    /// traversal/symlinks.
    func resolveNotebookPath(_ path: String) -> String? {
        guard !path.isEmpty, !path.contains("\0") else { return nil }
        if !path.hasPrefix("/") {
            return fileURL(for: path)?.path
        }
        let candidateURL = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
        let resolvedTarget = AppURL.resolvedURL(candidateURL).path
        for entry in entries {
            let given = entry.url.standardizedFileURL.path
            let resolvedRoot = AppURL.resolvedURL(entry.url).path
            guard AppURL.contains(base: resolvedRoot, resolvedTarget) else { continue }
            if resolvedTarget == resolvedRoot {
                return given
            }
            let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
            let relative = String(resolvedTarget.dropFirst(prefix.count))
            return entry.url.standardizedFileURL
                .appendingPathComponent(relative, isDirectory: false)
                .standardizedFileURL.path
        }
        return nil
    }

    /// Converts a `-UITesting --uitest-open` path into a virtual API path.
    /// Already-prefixed mount paths pass through; absolute paths translate via
    /// `virtualPath(for:)`; mountless relative paths default to `defaultMount`.
    func resolveInitialOpenPath(
        _ path: String,
        defaultMount: String = MountedFolders.appFolderName
    ) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("/") {
            if let virtual = virtualPath(for: URL(fileURLWithPath: trimmed)) {
                return virtual
            }
            let fallback = URL(fileURLWithPath: trimmed).lastPathComponent
            return "\(defaultMount)/\(fallback)"
        }
        if fileURL(for: trimmed) != nil {
            return trimmed
        }
        return "\(defaultMount)/\(trimmed)"
    }
}

/// Pure helpers for mount naming, validation, canonical overlap detection, and
/// `ganymede_server_start` config encoding (#465).
enum MountedFolders {
    /// Virtual mount name for the app's own Documents container (`On My iPhone/iPad › Ganymede`).
    static let appFolderName = "Ganymede"

    /// Stable UUID for the app's own folder mount.
    static let appFolderID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    /// Matches `ganymede_contents::validate_mount_name`: non-empty single path
    /// segment, not starting with `.`, no `/`, `\`, `\0`, or `:`.
    static func isValidMountName(_ name: String) -> Bool {
        guard !name.isEmpty,
              !name.hasPrefix("."),
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("\0"),
              !name.contains(":")
        else { return false }
        return true
    }

    /// Turns a folder's display/file name into a valid mount segment.
    static func sanitizeMountName(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return isValidMountName(cleaned) ? cleaned : "Folder"
    }

    /// Derives a mount name from `raw` that is valid and case-insensitively
    /// unique against `existing`, appending `" 2"`, `" 3"`, … on collision.
    static func uniqueName(from raw: String, existing: [String]) -> String {
        let base = sanitizeMountName(raw)
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) {
            return base
        }
        var n = 2
        while true {
            let candidate = "\(base) \(n)"
            if !taken.contains(candidate.lowercased()) {
                return candidate
            }
            n += 1
        }
    }

    /// Why a candidate folder cannot be mounted alongside existing folders.
    enum Overlap: Equatable, Sendable {
        /// The exact same canonical directory is already mounted.
        case duplicate(existingName: String)
        /// The candidate sits inside an already-mounted folder.
        case insideExisting(existingName: String)
        /// The candidate is an ancestor of an already-mounted folder.
        case containsExisting(existingName: String)

        var existingName: String {
            switch self {
            case .duplicate(let name), .insideExisting(let name), .containsExisting(let name):
                name
            }
        }

        func message(for candidateName: String) -> String {
            switch self {
            case .duplicate(let existing):
                "“\(existing)” is already in the sidebar."
            case .insideExisting(let existing):
                "“\(candidateName)” is already inside “\(existing)”."
            case .containsExisting(let existing):
                "“\(candidateName)” contains “\(existing)”, which is already in the sidebar. Remove “\(existing)” first to add its parent folder."
            }
        }
    }

    /// Checks whether `candidate` overlaps canonically with any mount in
    /// `existing` (identical, ancestor, or descendant), matching
    /// `ganymede-contents`'s canonical non-overlap rule.
    static func overlap(of candidate: URL, with existing: [MountTable.Entry]) -> Overlap? {
        let candidatePath = FileStamp.canonical(candidate)
        for entry in existing {
            let existingPath = FileStamp.canonical(entry.url)
            if candidatePath == existingPath {
                return .duplicate(existingName: entry.name)
            }
            if AppURL.contains(base: existingPath, candidatePath) {
                return .insideExisting(existingName: entry.name)
            }
            if AppURL.contains(base: candidatePath, existingPath) {
                return .containsExisting(existingName: entry.name)
            }
        }
        return nil
    }

    /// Encodes active mounts for `ganymede_server_start`'s `"mounts"` JSON key.
    static func serverConfigMounts(for table: MountTable) -> [[String: any Sendable]] {
        table.entries.map { entry in
            [
                "name": entry.name,
                "path": entry.url.path,
                "read_only": false,
            ]
        }
    }
}

/// Persisted record for one user-picked folder mount (#465).
struct SavedFolderMount: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    /// Stable virtual mount name chosen when the folder was added.
    var name: String
    /// Security-scoped bookmark data (on iOS, bookmarks carry the scope).
    var bookmark: Data
}

/// Stores picked folder bookmarks in `UserDefaults` and migrates the legacy
/// single-folder `rootFolderBookmark` once on upgrade (#465).
final class MountedFolderStore {
    static let defaultsKey = "mountedFolderBookmarks"
    static let legacyBookmarkKey = "rootFolderBookmark"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = UITestHarness.defaults) {
        self.defaults = defaults
    }

    func load() -> [SavedFolderMount] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let saved = try? JSONDecoder().decode([SavedFolderMount].self, from: data)
        else { return [] }
        return saved
    }

    func save(_ mounts: [SavedFolderMount]) {
        if let data = try? JSONEncoder().encode(mounts) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    /// One-time migration from the legacy single `rootFolderBookmark` key.
    /// Keeps the previously open folder as a picked mount beside `Ganymede`
    /// unless it is unreadable or overlaps the app's own folder. Always writes
    /// `defaultsKey` and removes `legacyKey` so removing the migrated folder
    /// later never resurrects it.
    @discardableResult
    func loadAndMigrate(
        appFolder: URL,
        legacyKey: String = MountedFolderStore.legacyBookmarkKey
    ) -> [SavedFolderMount] {
        if defaults.object(forKey: Self.defaultsKey) != nil {
            return load()
        }
        defer { defaults.removeObject(forKey: legacyKey) }
        guard let legacyData = defaults.data(forKey: legacyKey) else {
            save([])
            return []
        }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: legacyData, bookmarkDataIsStale: &stale) else {
            save([])
            return []
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              isDir.boolValue
        else {
            save([])
            return []
        }
        let appEntry = MountTable.Entry(name: MountedFolders.appFolderName, url: appFolder)
        guard MountedFolders.overlap(of: url, with: [appEntry]) == nil else {
            save([])
            return []
        }
        let name = MountedFolders.uniqueName(
            from: url.lastPathComponent,
            existing: [MountedFolders.appFolderName]
        )
        let bookmark = stale ? ((try? url.bookmarkData()) ?? legacyData) : legacyData
        let migrated = [SavedFolderMount(id: UUID(), name: name, bookmark: bookmark)]
        save(migrated)
        return migrated
    }

    func add(_ mount: SavedFolderMount) {
        var current = load()
        current.append(mount)
        save(current)
    }

    func remove(id: UUID) {
        var current = load()
        current.removeAll { $0.id == id }
        save(current)
    }

    func updateBookmark(_ data: Data, for id: UUID) {
        var current = load()
        guard let index = current.firstIndex(where: { $0.id == id }) else { return }
        current[index].bookmark = data
        save(current)
    }
}
