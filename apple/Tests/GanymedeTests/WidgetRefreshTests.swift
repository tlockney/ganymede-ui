import DeviceBridge
import XCTest

// Opt-in widget background refresh, App Group copy store, and deleted/renamed
// notebook cleanup (#494).
@MainActor
final class WidgetRefreshTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetRefreshTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func engine() throws -> String {
        try XCTUnwrap(
            ScriptRunner.bundledEngine(in: Bundle(for: Self.self)),
            "build/runner/engine.js is missing: run apple/scripts/bootstrap.sh"
        )
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "WidgetRefreshTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (defaults, suite)
    }

    private func writeNotebook(_ relativePath: String, code: String) throws -> URL {
        let url = folder.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let nb: [String: Any] = [
            "cells": [["cell_type": "code", "source": code]],
            "metadata": ["language_info": ["name": "typescript"]],
            "nbformat": 4,
            "nbformat_minor": 5,
        ]
        let data = try JSONSerialization.data(withJSONObject: nb)
        try data.write(to: url)
        return url
    }

    private func publish(_ store: WidgetStore, notebook: String, kind: String, title: String) throws {
        let bridge = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        bridge.addWidgets(PublishedWidgets(store: store), enabled: { true })
        bridge.setNotebook(notebook, for: 1)
        var reply: [String: Any]?
        bridge.respond(
            to: ["id": 1, "owner": 1, "method": "widget.update", "params": ["kind": kind, "content": ["title": title]]]
        ) { reply = $0 }
        XCTAssertTrue(reply?["result"] is NSNull)
    }

    // MARK: WidgetNotebooks

    func testWidgetNotebooksAddRefreshMoveRemoveAndPrune() throws {
        let copies = WidgetNotebooks(folder: folder.appendingPathComponent("Widgets", isDirectory: true))
        let a = try writeNotebook("dir/Alpha.ipynb", code: "return 1")
        let b = try writeNotebook("dir/sub/Beta.ipynb", code: "return 2")
        let sibling = try writeNotebook("dir2/Gamma.ipynb", code: "return 3")
        let flat = try writeNotebook("dir.ipynb", code: "return 4")

        let entryA = try copies.add(a)
        _ = try copies.add(b)
        _ = try copies.add(sibling)
        _ = try copies.add(flat)
        XCTAssertEqual(entryA.name, "Alpha")
        XCTAssertEqual(entryA.path, a.standardizedFileURL.path)
        XCTAssertEqual(copies.list().count, 4)

        // Adding the same notebook again refreshes its copy without duplicating.
        try Data("updated".utf8).write(to: a)
        XCTAssertEqual(try copies.add(a), entryA)
        XCTAssertEqual(copies.list().count, 4)
        XCTAssertEqual(try copies.data(forPath: a.path), Data("updated".utf8))

        // Folder move uses strict `/` boundary: dir2 and dir.ipynb stay untouched.
        let dirPath = folder.appendingPathComponent("dir").standardizedFileURL.path
        let movedDirPath = folder.appendingPathComponent("moved").standardizedFileURL.path
        XCTAssertEqual(try copies.move(from: dirPath, to: movedDirPath), 2)
        XCTAssertEqual(
            Set(copies.list().map(\.path)),
            [
                movedDirPath + "/Alpha.ipynb",
                movedDirPath + "/sub/Beta.ipynb",
                sibling.standardizedFileURL.path,
                flat.standardizedFileURL.path,
            ]
        )

        // Folder remove uses strict `/` boundary.
        XCTAssertEqual(try copies.remove(notebook: movedDirPath), 2)
        XCTAssertEqual(Set(copies.list().map(\.path)), [sibling.standardizedFileURL.path, flat.standardizedFileURL.path])
        XCTAssertThrowsError(try copies.data(for: entryA), "copy file deleted from disk")

        // Prune missing removes only copies whose original path no longer exists.
        try FileManager.default.removeItem(at: flat)
        XCTAssertEqual(try copies.pruneMissing(), 1)
        XCTAssertEqual(copies.list().map(\.path), [sibling.standardizedFileURL.path])
    }

    // MARK: WidgetCleanup & LocalFileSource wiring

    func testWidgetCleanupDeletesMovesAndPrunesBothStores() throws {
        let (defaults, _) = try makeDefaults()
        let store = UserDefaultsWidgetStore(defaults: defaults, widgetKind: nil, reloadsTimelines: false)
        let copies = WidgetNotebooks(folder: folder.appendingPathComponent("Widgets", isDirectory: true))

        let a = try writeNotebook("proj/A.ipynb", code: "return 1")
        let sibling = try writeNotebook("proj2/B.ipynb", code: "return 2")
        try publish(store, notebook: a.standardizedFileURL.path, kind: "k", title: "A")
        try publish(store, notebook: sibling.standardizedFileURL.path, kind: "k", title: "B")
        try publish(store, notebook: "shortcuts/pseudo.ipynb", kind: "k", title: "S")
        _ = try copies.add(a)
        _ = try copies.add(sibling)

        // Machine URLs are ignored (not local files).
        let remoteURL = try XCTUnwrap(URL(string: "ganymede-machine://m1/proj/A.ipynb"))
        XCTAssertEqual(WidgetCleanup.notebookDeleted(at: remoteURL, store: store, copies: copies), 0)
        XCTAssertEqual(store.load().count, 3)

        // Move folder: both store and copies follow; sibling prefix untouched.
        let oldDir = folder.appendingPathComponent("proj", isDirectory: true)
        let newDir = folder.appendingPathComponent("renamed", isDirectory: true)
        XCTAssertEqual(WidgetCleanup.notebookMoved(from: oldDir, to: newDir, store: store, copies: copies), 1)
        let movedA = newDir.appendingPathComponent("A.ipynb").standardizedFileURL.path
        XCTAssertEqual(Set(store.load().map(\.notebook)), [movedA, sibling.standardizedFileURL.path, "shortcuts/pseudo.ipynb"])
        XCTAssertEqual(Set(copies.list().map(\.path)), [movedA, sibling.standardizedFileURL.path])

        // Delete folder: drops movedA from both store and copies.
        XCTAssertEqual(WidgetCleanup.notebookDeleted(at: newDir, store: store, copies: copies), 1)
        XCTAssertEqual(Set(store.load().map(\.notebook)), [sibling.standardizedFileURL.path, "shortcuts/pseudo.ipynb"])
        XCTAssertEqual(copies.list().map(\.path), [sibling.standardizedFileURL.path])

        // Prune missing: drops deleted sibling, keeps pseudo-path.
        try FileManager.default.removeItem(at: sibling)
        XCTAssertEqual(WidgetCleanup.pruneMissing(store: store, copies: copies), 1)
        XCTAssertEqual(store.load().map(\.notebook), ["shortcuts/pseudo.ipynb"])
        XCTAssertEqual(copies.list(), [])
    }

    func testLocalFileSourceDeleteAndRenameWireToWidgetCleanup() async throws {
        let (defaults, _) = try makeDefaults()
        let store = UserDefaultsWidgetStore(defaults: defaults, widgetKind: nil, reloadsTimelines: false)
        let copies = WidgetNotebooks(folder: folder.appendingPathComponent("Widgets", isDirectory: true))

        let source = LocalFileSource(
            root: folder,
            deletesForGood: true,
            onDeleted: { url, resolved in
                await WidgetCleanup.notebookDeleted(at: url, resolvedPath: resolved, store: store, copies: copies)
            },
            onMoved: { oldURL, newURL, oldResolved in
                await WidgetCleanup.notebookMoved(from: oldURL, to: newURL, oldResolvedPath: oldResolved, store: store, copies: copies)
            }
        )

        let one = try writeNotebook("group/One.ipynb", code: "return 1")
        let two = try writeNotebook("group/Two.ipynb", code: "return 2")
        let other = try writeNotebook("group2/Other.ipynb", code: "return 3")
        // Store one entry with the parent-resolved path (`/private/var/...` on macOS)
        // to verify symlink-spelling matching on rename and delete.
        let oneResolved = WidgetCleanup.parentResolvedPath(for: one)
        try publish(store, notebook: oneResolved, kind: "k", title: "One")
        try publish(store, notebook: two.standardizedFileURL.path, kind: "k", title: "Two")
        try publish(store, notebook: other.standardizedFileURL.path, kind: "k", title: "Other")
        _ = try copies.add(one)
        _ = try copies.add(two)
        _ = try copies.add(other)

        // Rename single notebook through LocalFileSource.
        let renamedOne = try await source.rename(one, to: "Renamed.ipynb")
        let renamedOneResolved = WidgetCleanup.parentResolvedPath(for: renamedOne)
        XCTAssertTrue(store.load().contains { $0.notebook == renamedOneResolved })
        XCTAssertFalse(store.load().contains { $0.notebook == oneResolved })
        XCTAssertTrue(copies.list().contains { $0.path == renamedOne.standardizedFileURL.path })

        // Failed rename leaves widget entries intact.
        do {
            _ = try await source.rename(folder.appendingPathComponent("group/missing.ipynb"), to: "X.ipynb")
            XCTFail("expected error")
        } catch {}

        // Delete single notebook through LocalFileSource.
        _ = try await source.delete(renamedOne)
        XCTAssertFalse(store.load().contains { $0.notebook == renamedOneResolved })
        XCTAssertFalse(copies.list().contains { $0.path == renamedOne.standardizedFileURL.path })

        // Delete entire folder through LocalFileSource: drops `group/Two.ipynb`, keeps `group2/Other.ipynb`.
        _ = try await source.delete(folder.appendingPathComponent("group", isDirectory: true))
        XCTAssertEqual(store.load().map(\.notebook), [other.standardizedFileURL.path])
        XCTAssertEqual(copies.list().map(\.path), [other.standardizedFileURL.path])
    }

    // MARK: WidgetRefresher

    func testRefreshIntervals() {
        XCTAssertEqual(WidgetRefreshInterval.fifteenMinutes.seconds, 900)
        XCTAssertEqual(WidgetRefreshInterval.thirtyMinutes.seconds, 1800)
        XCTAssertEqual(WidgetRefreshInterval.hourly.seconds, 3600)
        XCTAssertEqual(WidgetRefreshInterval.threeHours.seconds, 10800)
        XCTAssertEqual(WidgetRefreshInterval.sixHours.seconds, 21600)
        XCTAssertEqual(WidgetRefreshInterval.allCases.map(\.label), ["15 minutes", "30 minutes", "1 hour", "3 hours", "6 hours"])
    }

    func testResolveTimelineNeverRunsWhenOffUnsetOptedOutOrMissingCopy() async throws {
        let (defaults, _) = try makeDefaults()
        defaults.set(true, forKey: AppGroup.widgetsKey)
        let store = UserDefaultsWidgetStore(defaults: defaults, widgetKind: nil, reloadsTimelines: false)
        let copies = WidgetNotebooks(folder: folder.appendingPathComponent("Widgets", isDirectory: true))
        let nb = try writeNotebook("Weather.ipynb", code: "return 1")
        let nbPath = nb.standardizedFileURL.path
        try publish(store, notebook: nbPath, kind: "today", title: "Cached")
        let selection = WidgetState.id(notebook: nbPath, kind: "today")

        var runs = 0
        let runner: (Data, String, UserDefaults) async -> ScriptResult = { _, _, _ in
            runs += 1
            return ScriptResult()
        }

        // Opt-in enabled, but no copy in WidgetNotebooks yet -> does not run, policy .never.
        let noCopy = await WidgetRefresher.resolveTimeline(
            defaults: defaults, selection: selection, refreshInBackground: true,
            interval: .hourly, notebooks: copies, run: runner
        )
        XCTAssertFalse(noCopy.ranBackgroundRefresh)
        XCTAssertEqual(noCopy.policy, .never)
        XCTAssertEqual(runs, 0)

        // Add copy, but opt-in toggle is off (default) -> does not run, policy .never.
        _ = try copies.add(nb)
        let optedOut = await WidgetRefresher.resolveTimeline(
            defaults: defaults, selection: selection, refreshInBackground: false,
            interval: .hourly, notebooks: copies, run: runner
        )
        XCTAssertFalse(optedOut.ranBackgroundRefresh)
        XCTAssertEqual(optedOut.policy, .never)
        XCTAssertEqual(runs, 0)
        if case let .shown(w) = optedOut.state {
            XCTAssertEqual(w.content.title, "Cached")
        } else {
            XCTFail("expected cached widget")
        }

        // Unset selection -> does not run, policy .never.
        let unset = await WidgetRefresher.resolveTimeline(
            defaults: defaults, selection: nil, refreshInBackground: true,
            interval: .hourly, notebooks: copies, run: runner
        )
        XCTAssertEqual(unset.state, .unset)
        XCTAssertEqual(unset.policy, .never)
        XCTAssertFalse(unset.ranBackgroundRefresh)
        XCTAssertEqual(runs, 0)

        // Master switch off -> does not run even when refreshInBackground is true and copy exists.
        defaults.set(false, forKey: AppGroup.widgetsKey)
        let off = await WidgetRefresher.resolveTimeline(
            defaults: defaults, selection: selection, refreshInBackground: true,
            interval: .hourly, notebooks: copies, run: runner
        )
        XCTAssertEqual(off.state, .off)
        XCTAssertEqual(off.policy, .never)
        XCTAssertFalse(off.ranBackgroundRefresh)
        XCTAssertEqual(runs, 0)
    }

    func testResolveTimelineOptInRunsRealScriptRunnerAndPublishesFreshWidget() async throws {
        let (defaults, _) = try makeDefaults()
        defaults.set(true, forKey: AppGroup.widgetsKey)
        let store = UserDefaultsWidgetStore(defaults: defaults, widgetKind: nil, reloadsTimelines: false)
        let copies = WidgetNotebooks(folder: folder.appendingPathComponent("Widgets", isDirectory: true))
        let nb = try writeNotebook("Weather.ipynb", code: """
        const temp: number = 19;
        await device.widget.update("today", {
          title: "Fresh",
          rows: [{ label: "Temp", value: temp, unit: "°C" }],
          tint: "blue",
          sparkline: [17, 18, 19]
        });
        """)
        let nbPath = nb.standardizedFileURL.path
        try publish(store, notebook: nbPath, kind: "today", title: "Stale")
        _ = try copies.add(nb)

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let selection = WidgetState.id(notebook: nbPath, kind: "today")
        let bundled = try engine()
        let outcome = await WidgetRefresher.resolveTimeline(
            defaults: defaults,
            selection: selection,
            refreshInBackground: true,
            interval: .thirtyMinutes,
            notebooks: copies,
            ledgerStore: MemoryLedgerStore(),
            now: fixedNow,
            engine: { bundled }
        )

        XCTAssertTrue(outcome.ranBackgroundRefresh)
        XCTAssertNil(outcome.refreshError)
        XCTAssertEqual(outcome.policy, .after(fixedNow.addingTimeInterval(30 * 60)))
        guard case let .shown(widget) = outcome.state else {
            return XCTFail("expected refreshed widget, got \(outcome.state)")
        }
        XCTAssertEqual(widget.content.title, "Fresh")
        XCTAssertEqual(widget.content.rows.first?.label, "Temp")
        XCTAssertEqual(widget.content.rows.first?.value, 19)
        XCTAssertEqual(widget.content.rows.first?.unit, "°C")
        XCTAssertEqual(widget.content.tint, "blue")
        XCTAssertEqual(widget.content.sparkline, [17, 18, 19])
    }

    func testResolveTimelineEnforcesAlwaysOnlyLedgerAndPreservesCachedWidgetOnError() async throws {
        let (defaults, _) = try makeDefaults()
        defaults.set(true, forKey: AppGroup.widgetsKey)
        let store = UserDefaultsWidgetStore(defaults: defaults, widgetKind: nil, reloadsTimelines: false)
        let copies = WidgetNotebooks(folder: folder.appendingPathComponent("Widgets", isDirectory: true))
        // Calls a permissioned API without a kept "Always" grant -> headless bridge denies it.
        let nb = try writeNotebook("Locate.ipynb", code: """
        await device.location.current();
        await device.widget.update("loc", { title: "Should Not Publish" });
        """)
        let nbPath = nb.standardizedFileURL.path
        try publish(store, notebook: nbPath, kind: "loc", title: "Cached")
        _ = try copies.add(nb)

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let bundled = try engine()
        let outcome = await WidgetRefresher.resolveTimeline(
            defaults: defaults,
            selection: WidgetState.id(notebook: nbPath, kind: "loc"),
            refreshInBackground: true,
            interval: .hourly,
            notebooks: copies,
            ledgerStore: MemoryLedgerStore(),
            now: fixedNow,
            engine: { bundled }
        )

        XCTAssertTrue(outcome.ranBackgroundRefresh)
        XCTAssertNotNil(outcome.refreshError, "permissioned call without Always grant must fail headless")
        XCTAssertEqual(outcome.policy, .after(fixedNow.addingTimeInterval(3600)))
        guard case let .shown(widget) = outcome.state else {
            return XCTFail("cached widget must remain shown after a failed refresh")
        }
        XCTAssertEqual(widget.content.title, "Cached")
    }

    func testResolveTimelineRespectsTightWidgetTimeBudget() async throws {
        let (defaults, _) = try makeDefaults()
        defaults.set(true, forKey: AppGroup.widgetsKey)
        let store = UserDefaultsWidgetStore(defaults: defaults, widgetKind: nil, reloadsTimelines: false)
        let copies = WidgetNotebooks(folder: folder.appendingPathComponent("Widgets", isDirectory: true))
        let nb = try writeNotebook("Slow.ipynb", code: "await new Promise(() => {})")
        let nbPath = nb.standardizedFileURL.path
        try publish(store, notebook: nbPath, kind: "slow", title: "Cached")
        _ = try copies.add(nb)

        XCTAssertLessThanOrEqual(WidgetRefresher.timeLimit, 10)
        let bundled = try engine()
        let outcome = await WidgetRefresher.resolveTimeline(
            defaults: defaults,
            selection: WidgetState.id(notebook: nbPath, kind: "slow"),
            refreshInBackground: true,
            interval: .fifteenMinutes,
            notebooks: copies,
            ledgerStore: MemoryLedgerStore(),
            timeLimit: 0.2,
            engine: { bundled }
        )

        XCTAssertTrue(outcome.ranBackgroundRefresh)
        XCTAssertEqual(outcome.refreshError, "the run took longer than 0.2 seconds and was stopped")
        guard case let .shown(widget) = outcome.state else {
            return XCTFail("cached widget must remain shown after timeout")
        }
        XCTAssertEqual(widget.content.title, "Cached")
    }
}
