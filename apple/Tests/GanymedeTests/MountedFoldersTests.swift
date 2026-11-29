import DeviceBridge
import XCTest

/// Unit tests for multi-root iOS folders (#465): mount naming, canonical
/// overlap detection, strict virtual <-> filesystem path containment, bookmark
/// persistence and legacy migration, and multi-root adapters (`PageRoot`,
/// `LocalFileSource`, `SidebarTree`, `SwitchSaveCoordinator`).
final class MountedFoldersTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MountedFoldersTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    private func makeFolder(_ relative: String) throws -> URL {
        let url = base.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func makeFile(_ relative: String, in folder: URL, contents: String = "{}") throws -> URL {
        let url = folder.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "MountedFoldersTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    // MARK: - Mount Name Validation & Disambiguation

    func testMountNameValidationMatchesServerRules() {
        XCTAssertTrue(MountedFolders.isValidMountName("Ganymede"))
        XCTAssertTrue(MountedFolders.isValidMountName("My Notes 2"))
        XCTAssertTrue(MountedFolders.isValidMountName("work-data_2026"))

        XCTAssertFalse(MountedFolders.isValidMountName(""))
        XCTAssertFalse(MountedFolders.isValidMountName("."))
        XCTAssertFalse(MountedFolders.isValidMountName(".."))
        XCTAssertFalse(MountedFolders.isValidMountName(".hidden"))
        XCTAssertFalse(MountedFolders.isValidMountName("a/b"))
        XCTAssertFalse(MountedFolders.isValidMountName("a\\b"))
        XCTAssertFalse(MountedFolders.isValidMountName("a:b"))
        XCTAssertFalse(MountedFolders.isValidMountName("a\0b"))
    }

    func testSanitizeAndUniqueNameDisambiguatesCaseInsensitively() {
        XCTAssertEqual(MountedFolders.sanitizeMountName(".secret"), "secret")
        XCTAssertEqual(MountedFolders.sanitizeMountName("..."), "Folder")
        XCTAssertEqual(MountedFolders.sanitizeMountName("a/b:c\\d"), "a-b-c-d")
        XCTAssertEqual(MountedFolders.sanitizeMountName("   "), "Folder")

        XCTAssertEqual(
            MountedFolders.uniqueName(from: "Notes", existing: ["Ganymede"]),
            "Notes"
        )
        XCTAssertEqual(
            MountedFolders.uniqueName(from: "ganymede", existing: ["Ganymede"]),
            "ganymede 2"
        )
        XCTAssertEqual(
            MountedFolders.uniqueName(from: "Notes", existing: ["Ganymede", "notes", "NOTES 2"]),
            "Notes 3"
        )
    }

    // MARK: - Canonical Overlap Detection

    func testOverlapDetectsDuplicateSymlinkNestedAndAncestorWithoutFalsePositiveOnPrefix() throws {
        let appDir = try makeFolder("Ganymede")
        let work = try makeFolder("Work")
        let workSub = try makeFolder("Work/Sub")
        let work2 = try makeFolder("Work2")
        let workLink = base.appendingPathComponent("WorkLink", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: workLink, withDestinationURL: work)

        let existing = [
            MountTable.Entry(name: "Ganymede", url: appDir),
            MountTable.Entry(name: "Work", url: work),
        ]

        XCTAssertEqual(MountedFolders.overlap(of: work, with: existing), .duplicate(existingName: "Work"))
        XCTAssertEqual(MountedFolders.overlap(of: workLink, with: existing), .duplicate(existingName: "Work"))
        XCTAssertEqual(MountedFolders.overlap(of: workSub, with: existing), .insideExisting(existingName: "Work"))
        XCTAssertEqual(MountedFolders.overlap(of: base, with: existing), .containsExisting(existingName: "Ganymede"))
        // Sibling sharing a string prefix must not falsely collide.
        XCTAssertNil(MountedFolders.overlap(of: work2, with: existing))
    }

    // MARK: - MountTable Path Translation & Security Containment

    func testMountTableTranslatesAcrossMultipleMountsAndRejectsTraversalAndEscapes() throws {
        let appDir = try makeFolder("Ganymede")
        let notesDir = try makeFolder("Notes")
        let outsideDir = try makeFolder("Secret")
        let appNb = try makeFile("intro.ipynb", in: appDir)
        let notesNb = try makeFile("sub/plan.ipynb", in: notesDir)
        let secretFile = try makeFile("secret.ipynb", in: outsideDir)

        // Symlink inside Notes escaping outside all mounts.
        let escapeOutside = notesDir.appendingPathComponent("escape.ipynb")
        try FileManager.default.createSymbolicLink(at: escapeOutside, withDestinationURL: secretFile)
        // Symlink inside Notes pointing into sibling mount Ganymede: MUST still be rejected!
        let escapeSibling = notesDir.appendingPathComponent("to-app.ipynb")
        try FileManager.default.createSymbolicLink(at: escapeSibling, withDestinationURL: appNb)

        let table = MountTable([
            .init(name: "Ganymede", url: appDir),
            .init(name: "Notes", url: notesDir),
        ])

        // Valid virtual -> fileURL
        XCTAssertEqual(table.fileURL(for: "Ganymede")?.standardizedFileURL, appDir.standardizedFileURL)
        XCTAssertEqual(table.fileURL(for: "Ganymede/intro.ipynb")?.standardizedFileURL, appNb.standardizedFileURL)
        XCTAssertEqual(table.fileURL(for: "Notes/sub/plan.ipynb")?.standardizedFileURL, notesNb.standardizedFileURL)

        // Valid fileURL -> virtual
        XCTAssertEqual(table.virtualPath(for: appDir), "Ganymede")
        XCTAssertEqual(table.virtualPath(for: appNb), "Ganymede/intro.ipynb")
        XCTAssertEqual(table.virtualPath(for: notesNb), "Notes/sub/plan.ipynb")
        XCTAssertNil(table.virtualPath(for: secretFile))

        // Invalid & traversal virtual paths rejected
        XCTAssertNil(table.fileURL(for: ""))
        XCTAssertNil(table.fileURL(for: "/Ganymede/intro.ipynb"))
        XCTAssertNil(table.fileURL(for: "Unknown/intro.ipynb"))
        XCTAssertNil(table.fileURL(for: "Notes/../Ganymede/intro.ipynb"))
        XCTAssertNil(table.fileURL(for: "Notes/sub/../../Secret/secret.ipynb"))
        XCTAssertNil(table.fileURL(for: "Notes/./sub/plan.ipynb"))
        XCTAssertNil(table.fileURL(for: "Notes//plan.ipynb"))
        XCTAssertNil(table.fileURL(for: "Notes\\sub\\plan.ipynb"))
        XCTAssertNil(table.fileURL(for: "Notes/plan.ipynb\0"))

        // Symlinks escaping a mount (outside OR into sibling mount) rejected!
        XCTAssertNil(table.fileURL(for: "Notes/escape.ipynb"))
        XCTAssertNil(table.fileURL(for: "Notes/to-app.ipynb"))

        // resolveNotebookPath handles both virtual API paths and canonical absolute paths
        XCTAssertEqual(table.resolveNotebookPath("Notes/sub/plan.ipynb"), notesNb.standardizedFileURL.path)
        let canonicalNotesNb = AppURL.resolvedURL(notesNb).path
        XCTAssertEqual(table.resolveNotebookPath(canonicalNotesNb), notesNb.standardizedFileURL.path)
        XCTAssertNil(table.resolveNotebookPath(secretFile.path))
        XCTAssertNil(table.resolveNotebookPath("Notes/../Ganymede/intro.ipynb"))
        XCTAssertNil(table.resolveNotebookPath("Notes/escape.ipynb"))
        XCTAssertNil(table.resolveNotebookPath("Notes/to-app.ipynb"))
    }

    func testResolveInitialOpenPathSupportsMountlessVirtualAndAbsolutePaths() throws {
        let appDir = try makeFolder("Ganymede")
        let notesDir = try makeFolder("Notes")
        let notesNb = try makeFile("plan.ipynb", in: notesDir)
        let table = MountTable([
            .init(name: "Ganymede", url: appDir),
            .init(name: "Notes", url: notesDir),
        ])

        XCTAssertEqual(table.resolveInitialOpenPath("guide.ipynb"), "Ganymede/guide.ipynb")
        XCTAssertEqual(table.resolveInitialOpenPath("Notes/plan.ipynb"), "Notes/plan.ipynb")
        XCTAssertEqual(table.resolveInitialOpenPath(notesNb.path), "Notes/plan.ipynb")
    }

    func testServerConfigMountsEncodesEveryEntry() throws {
        let appDir = try makeFolder("Ganymede")
        let notesDir = try makeFolder("Notes")
        let table = MountTable([
            .init(name: "Ganymede", url: appDir),
            .init(name: "Notes", url: notesDir),
        ])
        let encoded = MountedFolders.serverConfigMounts(for: table)
        XCTAssertEqual(encoded.count, 2)
        XCTAssertEqual(encoded[0]["name"] as? String, "Ganymede")
        XCTAssertEqual(encoded[0]["path"] as? String, appDir.path)
        XCTAssertEqual(encoded[0]["read_only"] as? Bool, false)
        XCTAssertEqual(encoded[1]["name"] as? String, "Notes")
        XCTAssertEqual(encoded[1]["path"] as? String, notesDir.path)
    }

    // MARK: - Persistence & Legacy Migration

    func testStoreMigratesLegacySingleFolderBookmarkOnceAndNeverResurrectsAfterRemove() throws {
        let defaults = try makeDefaults()
        let appDir = try makeFolder("Ganymede")
        let vault = try makeFolder("Vault")
        let legacyBookmark = try vault.bookmarkData()
        defaults.set(legacyBookmark, forKey: MountedFolderStore.legacyBookmarkKey)

        let store = MountedFolderStore(defaults: defaults)
        let migrated = store.loadAndMigrate(appFolder: appDir)
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated[0].name, "Vault")
        XCTAssertNil(defaults.data(forKey: MountedFolderStore.legacyBookmarkKey), "legacy key cleared")

        // Removing the migrated folder persists an empty list and must not re-migrate.
        store.remove(id: migrated[0].id)
        XCTAssertEqual(store.load(), [])
        XCTAssertEqual(store.loadAndMigrate(appFolder: appDir), [])
    }

    func testStoreMigrationSkipsOverlappingAppFolderAndCorruptBookmarks() throws {
        let defaults1 = try makeDefaults()
        let appDir = try makeFolder("Ganymede")
        let nested = try makeFolder("Ganymede/Sub")
        defaults1.set(try nested.bookmarkData(), forKey: MountedFolderStore.legacyBookmarkKey)
        let store1 = MountedFolderStore(defaults: defaults1)
        XCTAssertEqual(store1.loadAndMigrate(appFolder: appDir), [])
        XCTAssertNil(defaults1.data(forKey: MountedFolderStore.legacyBookmarkKey))

        let defaults2 = try makeDefaults()
        defaults2.set(Data([0xDE, 0xAD, 0xBE, 0xEF]), forKey: MountedFolderStore.legacyBookmarkKey)
        let store2 = MountedFolderStore(defaults: defaults2)
        XCTAssertEqual(store2.loadAndMigrate(appFolder: appDir), [])
        XCTAssertNil(defaults2.data(forKey: MountedFolderStore.legacyBookmarkKey))
    }

    func testStoreMigrationDisambiguatesFolderNamedGanymede() throws {
        let defaults = try makeDefaults()
        let appDir = try makeFolder("AppDocs")
        let picked = try makeFolder("Picked/Ganymede")
        defaults.set(try picked.bookmarkData(), forKey: MountedFolderStore.legacyBookmarkKey)

        let store = MountedFolderStore(defaults: defaults)
        let migrated = store.loadAndMigrate(appFolder: appDir)
        XCTAssertEqual(migrated.map(\.name), ["Ganymede 2"])
    }

    // MARK: - Multi-Root Adapters

    func testPageRootAndLocalFileSourceResolveAcrossMounts() throws {
        let appDir = try makeFolder("Ganymede")
        let notesDir = try makeFolder("Notes")
        let appNb = try makeFile("a.ipynb", in: appDir)
        let notesNb = try makeFile("dir/b.ipynb", in: notesDir)
        let outside = try makeFile("x.ipynb", in: try makeFolder("Other"))

        let table = MountTable([
            .init(name: "Ganymede", url: appDir),
            .init(name: "Notes", url: notesDir),
        ])
        let root = PageRoot(url: appDir, mounts: table)

        XCTAssertEqual(root.resolveFile("Ganymede/a.ipynb")?.standardizedFileURL, appNb.standardizedFileURL)
        XCTAssertEqual(root.resolveFile("Notes/dir/b.ipynb")?.standardizedFileURL, notesNb.standardizedFileURL)
        XCTAssertNil(root.resolveFile("Notes/../Ganymede/a.ipynb"))
        XCTAssertEqual(
            root.files(["Ganymede/a.ipynb", "Notes/../secret.ipynb", "Notes/dir/b.ipynb"]).map(\.standardizedFileURL),
            [appNb.standardizedFileURL, notesNb.standardizedFileURL]
        )

        let source = LocalFileSource.multiRoot(table)
        XCTAssertEqual(source.serverPath(appNb), "Ganymede/a.ipynb")
        XCTAssertEqual(source.serverPath(notesNb), "Notes/dir/b.ipynb")
        XCTAssertEqual(source.serverPath(outside), "")
    }

    func testSidebarTreeSupportsMultipleMountRoots() throws {
        let appDir = try makeFolder("Ganymede")
        let appSub = try makeFolder("Ganymede/Sub")
        let appNested = try makeFile("Sub/x.ipynb", in: appDir)
        let notesDir = try makeFolder("Notes")
        let notesFile = try makeFile("note.ipynb", in: notesDir)
        let outsideFile = try makeFile("stray.ipynb", in: base)

        let subEntry = FolderEntry(url: appSub, isDirectory: true)
        let nestedEntry = FolderEntry(url: appNested, isDirectory: false)
        let notesEntry = FolderEntry(url: notesFile, isDirectory: false)
        let strayEntry = FolderEntry(url: outsideFile, isDirectory: false)
        let roots: Set<URL> = [appDir, notesDir]

        var tree = SidebarTree()
        _ = tree.listed([subEntry], in: appDir, keeping: nil, roots: roots)
        _ = tree.listed([nestedEntry], in: appSub, keeping: nestedEntry, roots: roots)
        let keptNotes = tree.listed([notesEntry], in: notesDir, keeping: notesEntry, roots: roots)

        XCTAssertEqual(keptNotes, notesEntry)
        XCTAssertTrue(tree.lists(subEntry, roots: roots))
        XCTAssertTrue(tree.lists(nestedEntry, roots: roots))
        XCTAssertTrue(tree.lists(notesEntry, roots: roots))
        XCTAssertFalse(tree.lists(strayEntry, roots: roots))
        XCTAssertNil(tree.parent(of: subEntry, roots: roots))
        XCTAssertNil(tree.parent(of: notesEntry, roots: roots))
        XCTAssertEqual(tree.parent(of: nestedEntry, roots: roots)?.url, appSub)
    }

    @MainActor
    func testSwitchSaveGuardFormatsRemoveFolderPromptAndBlocksDirtyNotebook() async {
        let guarder = SwitchSaveCoordinator(afterAlertDismiss: {})
        var seenPrompt: BlockedSwitchPrompt?
        var committed = false
        let target = SwitchSaveTarget(
            name: { "Plan" },
            save: { .failed },
            download: {}
        )

        let proceeded = await guarder.guardSwitch(
            targets: [target],
            action: .removingFolder("Notes"),
            askChoice: { prompt in
                seenPrompt = prompt
                return .switchWithoutSaving
            },
            commit: { committed = true }
        )

        XCTAssertTrue(proceeded)
        XCTAssertTrue(committed)
        XCTAssertEqual(seenPrompt?.action, .removingFolder("Notes"))
        XCTAssertEqual(seenPrompt?.discardButtonTitle, "Remove Without Saving")
        XCTAssertEqual(seenPrompt?.title, "Save “Plan” before removing “Notes”?")
    }
}
