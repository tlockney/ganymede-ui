import XCTest

final class FolderMountsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderMountsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testSanitizeAndUniqueNames() {
        XCTAssertEqual(FolderMounts.sanitizeName("Notes"), "Notes")
        XCTAssertEqual(FolderMounts.sanitizeName("..hidden"), "hidden")
        XCTAssertEqual(FolderMounts.sanitizeName("..."), "Folder")
        XCTAssertEqual(FolderMounts.sanitizeName("   "), "Folder")
        XCTAssertEqual(FolderMounts.sanitizeName("a/b\\c:d"), "a-b-c-d")

        // Reserves "Ganymede" case-insensitively and disambiguates duplicates.
        XCTAssertEqual(FolderMounts.uniqueName(for: "Ganymede", existing: []), "Ganymede 2")
        XCTAssertEqual(FolderMounts.uniqueName(for: "ganymede", existing: []), "ganymede 2")
        XCTAssertEqual(FolderMounts.uniqueName(for: "Notes", existing: ["Ganymede"]), "Notes")
        XCTAssertEqual(FolderMounts.uniqueName(for: "Notes", existing: ["Ganymede", "Notes"]), "Notes 2")
        XCTAssertEqual(FolderMounts.uniqueName(for: "notes", existing: ["Ganymede", "Notes", "Notes 2"]), "notes 3")
    }

    func testCanonicalOverlapCheckUsesPathComponents() throws {
        let foo = root.appendingPathComponent("foo")
        let fooChild = foo.appendingPathComponent("child")
        let foobar = root.appendingPathComponent("foobar")
        let symlink = root.appendingPathComponent("foo-link")
        try FileManager.default.createDirectory(at: fooChild, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: foobar, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: foo)

        XCTAssertTrue(FolderMounts.overlaps(foo, foo))
        XCTAssertTrue(FolderMounts.overlaps(foo, fooChild))
        XCTAssertTrue(FolderMounts.overlaps(fooChild, foo))
        XCTAssertTrue(FolderMounts.overlaps(foo, symlink))
        XCTAssertFalse(FolderMounts.overlaps(foo, foobar), "string prefix without separator is not an overlap")
    }

    func testBidirectionalPathMappingAndCanonicalToGiven() throws {
        let appDir = root.appendingPathComponent("app")
        let notesDir = root.appendingPathComponent("notes")
        let subDir = notesDir.appendingPathComponent("sub")
        let outsideDir = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        // Create a symlink alias to exercise canonical vs given URL mapping.
        let alias = root.appendingPathComponent("notes-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: notesDir)

        let mounts = [
            MountMapping(name: "Ganymede", given: appDir),
            MountMapping(name: "Notes", given: alias),
        ]

        // Existing and not-yet-existing files under alias and canonical paths both map cleanly.
        let existingNotebook = subDir.appendingPathComponent("Existing.ipynb")
        try Data("{}".utf8).write(to: existingNotebook)
        let newNotebook = alias.appendingPathComponent("sub/Lab.ipynb")
        XCTAssertEqual(FolderMounts.apiPath(for: alias.appendingPathComponent("sub/Existing.ipynb"), in: mounts), "Notes/sub/Existing.ipynb")
        XCTAssertEqual(FolderMounts.apiPath(for: newNotebook, in: mounts), "Notes/sub/Lab.ipynb")
        XCTAssertEqual(FolderMounts.apiPath(for: notesDir, in: mounts), "Notes")
        XCTAssertNil(FolderMounts.apiPath(for: outsideDir.appendingPathComponent("X.ipynb"), in: mounts))

        // Virtual API path resolves back under the mount's given URL.
        XCTAssertEqual(
            FolderMounts.fileURL(forApiPath: "Notes/sub/Lab.ipynb", in: mounts)?.path,
            alias.appendingPathComponent("sub/Lab.ipynb").standardizedFileURL.path)
        XCTAssertEqual(
            FolderMounts.fileURL(forApiPath: "Ganymede", in: mounts)?.path,
            appDir.standardizedFileURL.path)
        XCTAssertNil(FolderMounts.fileURL(forApiPath: "", in: mounts))
        XCTAssertNil(FolderMounts.fileURL(forApiPath: "Unknown/A.ipynb", in: mounts))
        XCTAssertNil(FolderMounts.fileURL(forApiPath: "Notes/../app/A.ipynb", in: mounts))

        // Canonical absolute path from server (realpath of notesDir) rewrites back to alias (given).
        let canonicalExisting = FolderMounts.canonicalURL(notesDir).appendingPathComponent("sub/Existing.ipynb").path
        XCTAssertEqual(
            FolderMounts.canonicalToGiven(canonicalExisting, in: mounts),
            alias.appendingPathComponent("sub/Existing.ipynb").standardizedFileURL.path)
        let canonicalFile = FolderMounts.canonicalURL(notesDir).appendingPathComponent("sub/Lab.ipynb").path
        XCTAssertEqual(
            FolderMounts.canonicalToGiven(canonicalFile, in: mounts),
            alias.appendingPathComponent("sub/Lab.ipynb").standardizedFileURL.path)
        XCTAssertEqual(FolderMounts.canonicalToGiven("/unmatched/file.ipynb", in: mounts), "/unmatched/file.ipynb")

        // Mount membership helpers.
        XCTAssertEqual(FolderMounts.mountName(ofApiPath: "Notes/sub/Lab.ipynb"), "Notes")
        XCTAssertEqual(FolderMounts.mountName(ofApiPath: "Ganymede"), "Ganymede")
        XCTAssertNil(FolderMounts.mountName(ofApiPath: ""))
        XCTAssertTrue(FolderMounts.isPath("Notes/Lab.ipynb", inMount: "Notes"))
        XCTAssertFalse(FolderMounts.isPath("Notes 2/Lab.ipynb", inMount: "Notes"))
    }

    func testBookmarkPersistenceAndLegacyMigration() throws {
        let suite = "FolderMountsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let appDir = root.appendingPathComponent("Documents")
        let pickedDir = root.appendingPathComponent("Research")
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pickedDir, withIntermediateDirectories: true)

        // Legacy single-folder bookmark migrates into mountedFolderBookmarks and clears old key.
        let legacyData = try FolderMounts.bookmarkData(for: pickedDir)
        defaults.set(legacyData, forKey: FolderMounts.legacyBookmarkKey)

        let migrated = FolderMounts.migrateLegacyBookmarkIfNeeded(defaults: defaults, appFolderURL: appDir)
        XCTAssertNil(defaults.data(forKey: FolderMounts.legacyBookmarkKey))
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated[0].name, "Research")
        XCTAssertEqual(FolderMounts.loadSaved(defaults: defaults), migrated)

        // A legacy bookmark overlapping the app folder is dropped cleanly instead of duplicated.
        let appBookmark = try FolderMounts.bookmarkData(for: appDir)
        defaults.set(appBookmark, forKey: FolderMounts.legacyBookmarkKey)
        let afterAppLegacy = FolderMounts.migrateLegacyBookmarkIfNeeded(defaults: defaults, appFolderURL: appDir)
        XCTAssertNil(defaults.data(forKey: FolderMounts.legacyBookmarkKey))
        XCTAssertEqual(afterAppLegacy.count, 1)
    }
}
