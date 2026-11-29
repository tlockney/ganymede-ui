import DeviceBridge
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One folder shown as its own top-level mount on iPad and iPhone (#465).
/// The app's own folder (`Ganymede`) is always present and never removable;
/// user-picked folders carry a persisted security-scoped bookmark and become
/// unavailable (`url == nil`) if the bookmark can no longer be resolved or the
/// folder disappears from disk.
struct MountedFolder: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    /// Local directory URL, or `nil` when a saved bookmark could not be resolved
    /// or the directory is missing on disk.
    let url: URL?
    let bookmark: Data?
    let isAppFolder: Bool

    var isAvailable: Bool { url != nil }

    var mapping: MountMapping? {
        url.map { MountMapping(name: name, given: $0) }
    }
}

/// Maps a mount's virtual name (`"Ganymede"`, `"Notes"`) to both its given
/// directory URL (as surfaced by iOS/macOS file pickers) and its canonical
/// (`realpath`) directory URL (as reported by the embedded Ganymede server in
/// `JPY_SESSION_NAME` and write callbacks).
struct MountMapping: Equatable, Hashable, Sendable {
    let name: String
    let given: URL
    let canonical: URL

    init(name: String, given: URL, canonical: URL? = nil) {
        self.name = name
        self.given = given.standardizedFileURL
        // Never call `.standardizedFileURL` on canonical paths: on macOS it
        // strips `/private` from `/private/var` only when the path exists on
        // disk, breaking prefix matching between existing mounts and unsaved
        // child paths (#465).
        if let canonical {
            self.canonical = URL(fileURLWithPath: canonical.standardized.path)
        } else {
            self.canonical = FolderMounts.canonicalURL(given)
        }
    }
}

/// Persisted record for a user-picked mounted folder in `UserDefaults`.
struct SavedFolderMount: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let bookmark: Data
}

/// Pure helpers for multi-root mounted folders on iPad and iPhone (#465):
/// naming, canonical overlap detection, bidirectional virtual/OS path
/// translation, and bookmark persistence + migration from legacy single-folder
/// `"rootFolderBookmark"`.
enum FolderMounts {
    static let appFolderName = "Ganymede"
    static let appFolderID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let bookmarksKey = "mountedFolderBookmarks"
    static let legacyBookmarkKey = "rootFolderBookmark"

    static func appFolder(url: URL) -> MountedFolder {
        MountedFolder(
            id: appFolderID,
            name: appFolderName,
            url: url.standardizedFileURL,
            bookmark: nil,
            isAppFolder: true)
    }

    /// Canonical filesystem path matching Rust `std::fs::canonicalize`
    /// (`realpath`, keeping `/private` on Apple platforms). When `url` does not
    /// exist yet (for example, an unsaved notebook path), canonicalizes its
    /// deepest existing ancestor and re-appends the remaining components.
    static func canonicalPath(_ url: URL) -> String {
        if let real = realPath(url) {
            return real
        }
        var current = url.standardized
        var tail: [String] = []
        while current.path != "/" && !current.path.isEmpty {
            let component = current.lastPathComponent
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            tail.append(component)
            current = parent
            if let real = realPath(current) {
                let base = real == "/" ? "" : real
                return base + "/" + tail.reversed().joined(separator: "/")
            }
        }
        return FileStamp.canonical(url)
    }

    static func canonicalURL(_ url: URL) -> URL {
        URL(fileURLWithPath: canonicalPath(url))
    }

    private static func realPath(_ url: URL) -> String? {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path, let real = realpath(path, nil) else { return nil }
            defer { free(real) }
            return String(cString: real)
        }
    }

    /// Sanitizes a folder name so it satisfies Ganymede's mount name rules:
    /// non-empty, no leading `.`, and no `/`, `\`, `:`, or NUL characters.
    static func sanitizeName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let replaced = String(trimmed.map { ch -> Character in
            switch ch {
            case "/", "\\", ":", "\0":
                return "-"
            default:
                return ch
            }
        })
        let withoutLeadingDots = replaced.drop { $0 == "." }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if withoutLeadingDots.isEmpty || withoutLeadingDots == "." || withoutLeadingDots == ".." {
            return "Folder"
        }
        return withoutLeadingDots
    }

    /// Returns a mount name derived from `raw` that does not collide
    /// case-insensitively with any name in `existing` (or with `"Ganymede"`
    /// when `reservingAppFolder` is true).
    static func uniqueName(
        for raw: String,
        existing: [String],
        reservingAppFolder: Bool = true
    ) -> String {
        let base = sanitizeName(raw)
        var used = Set(existing.map { $0.lowercased() })
        if reservingAppFolder {
            used.insert(appFolderName.lowercased())
        }
        if !used.contains(base.lowercased()) {
            return base
        }
        var suffix = 2
        while used.contains("\(base) \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }

    private static func normalizedComponents(_ canonicalPath: String) -> [String] {
        // Purely lexical splitting: never call `.standardizedFileURL`, which
        // strips `/private` on macOS only for paths that currently exist.
        let parts = canonicalPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return canonicalPath.hasPrefix("/") ? ["/"] + parts : parts
    }

    /// True when `a` and `b` are the same canonical directory or one is nested
    /// inside the other (component-wise, so `/tmp/foo` does not overlap `/tmp/foobar`).
    static func overlaps(_ a: URL, _ b: URL) -> Bool {
        let ac = normalizedComponents(canonicalPath(a))
        let bc = normalizedComponents(canonicalPath(b))
        return ac == bc || ac.starts(with: bc) || bc.starts(with: ac)
    }

    /// The first mounted folder in `mounts` whose URL overlaps `url`, if any.
    static func overlappingMount(for url: URL, in mounts: [MountedFolder]) -> MountedFolder? {
        mounts.first { mount in
            guard let mountURL = mount.url else { return false }
            return overlaps(url, mountURL)
        }
    }

    /// Converts a local file or directory URL into its virtual multi-root API
    /// path (`"<mount>"` or `"<mount>/<rel>"`), using longest canonical prefix
    /// matching across `mounts`. Returns `nil` when `url` is outside all mounts.
    static func apiPath(for url: URL, in mounts: [MountMapping]) -> String? {
        let target = normalizedComponents(canonicalPath(url))
        var best: (depth: Int, mount: MountMapping, rel: ArraySlice<String>)?
        for mount in mounts {
            let root = normalizedComponents(mount.canonical.path)
            guard target.starts(with: root) else { continue }
            if best == nil || root.count > best!.depth {
                best = (root.count, mount, target.dropFirst(root.count))
            }
        }
        guard let best else { return nil }
        if best.rel.isEmpty {
            return best.mount.name
        }
        return ([best.mount.name] + Array(best.rel)).joined(separator: "/")
    }

    /// Resolves a virtual multi-root API path (`"<mount>"` or `"<mount>/<rel>"`)
    /// to a local URL under the matching mount's `given` directory. Returns
    /// `nil` for the virtual root `""`, unknown mounts, or traversal segments.
    static func fileURL(forApiPath apiPath: String, in mounts: [MountMapping]) -> URL? {
        let trimmed = apiPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let mountName = parts.first else { return nil }
        let rest = parts.dropFirst()
        if rest.contains(".") || rest.contains("..") { return nil }
        guard let mount = mounts.first(where: { $0.name == mountName }) else { return nil }
        var url = mount.given
        for part in rest {
            url.appendPathComponent(part)
        }
        return url.standardizedFileURL
    }

    /// Rewrites an absolute path reported by the server under a mount's
    /// canonical path (e.g. `/private/var/...`) to the corresponding path under
    /// the mount's `given` URL (e.g. `/var/...`), leaving unmatched paths intact.
    static func canonicalToGiven(_ absPath: String, in mounts: [MountMapping]) -> String {
        guard absPath.hasPrefix("/") else { return absPath }
        let target = normalizedComponents(canonicalPath(URL(fileURLWithPath: absPath)))
        var best: (depth: Int, mount: MountMapping, rel: ArraySlice<String>)?
        for mount in mounts {
            let root = normalizedComponents(mount.canonical.path)
            guard target.starts(with: root) else { continue }
            if best == nil || root.count > best!.depth {
                best = (root.count, mount, target.dropFirst(root.count))
            }
        }
        guard let best else { return absPath }
        var url = best.mount.given
        for part in best.rel {
            url.appendPathComponent(part)
        }
        return url.standardizedFileURL.path
    }

    /// The leading mount segment of a virtual API path, or `nil` for `""`.
    static func mountName(ofApiPath apiPath: String) -> String? {
        let trimmed = apiPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        return trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map(String.init)
    }

    /// True when `apiPath` is the mount `name` itself or inside it.
    static func isPath(_ apiPath: String, inMount name: String) -> Bool {
        mountName(ofApiPath: apiPath) == name
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: - Persistence & legacy migration

    static func loadSaved(defaults: UserDefaults = .standard) -> [SavedFolderMount] {
        guard let data = defaults.data(forKey: bookmarksKey),
              let decoded = try? JSONDecoder().decode([SavedFolderMount].self, from: data)
        else { return [] }
        return decoded
    }

    static func save(_ mounts: [SavedFolderMount], defaults: UserDefaults = .standard) {
        if mounts.isEmpty {
            defaults.removeObject(forKey: bookmarksKey)
        } else if let data = try? JSONEncoder().encode(mounts) {
            defaults.set(data, forKey: bookmarksKey)
        }
    }

    static func bookmarkData(for url: URL) throws -> Data {
        try url.bookmarkData()
    }

    static func resolveBookmark(_ data: Data) -> (url: URL, stale: Bool)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else {
            return nil
        }
        return (url, stale)
    }

    /// Migrates the legacy single-folder `"rootFolderBookmark"` (if present)
    /// into `mountedFolderBookmarks` and removes the legacy key. Skips adding
    /// it when it resolves to or overlaps `appFolderURL` or an existing saved
    /// folder. Returns the resulting list of saved user mounts.
    @discardableResult
    static func migrateLegacyBookmarkIfNeeded(
        defaults: UserDefaults = .standard,
        appFolderURL: URL
    ) -> [SavedFolderMount] {
        var saved = loadSaved(defaults: defaults)
        guard let legacyData = defaults.data(forKey: legacyBookmarkKey) else {
            return saved
        }
        defaults.removeObject(forKey: legacyBookmarkKey)

        guard let resolved = resolveBookmark(legacyData) else {
            return saved
        }
        let accessing = resolved.url.startAccessingSecurityScopedResource()
        defer { if accessing { resolved.url.stopAccessingSecurityScopedResource() } }

        guard !overlaps(resolved.url, appFolderURL) else {
            return saved
        }
        // Avoid duplicating an already-migrated bookmark for an overlapping path.
        for existing in saved {
            if let existingResolved = resolveBookmark(existing.bookmark) {
                let existingAccess = existingResolved.url.startAccessingSecurityScopedResource()
                defer { if existingAccess { existingResolved.url.stopAccessingSecurityScopedResource() } }
                if overlaps(resolved.url, existingResolved.url) {
                    return saved
                }
            }
        }
        let data = resolved.stale ? ((try? bookmarkData(for: resolved.url)) ?? legacyData) : legacyData
        let name = uniqueName(for: resolved.url.lastPathComponent, existing: saved.map(\.name))
        saved.append(SavedFolderMount(id: UUID(), name: name, bookmark: data))
        save(saved, defaults: defaults)
        return saved
    }
}
