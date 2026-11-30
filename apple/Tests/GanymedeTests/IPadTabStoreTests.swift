import XCTest

@MainActor
final class IPadTabStoreTests: XCTestCase {
    private final class SpyWebViewStore: IPadWebViewRetiring {
        var retiredCount = 0
        func retire() { retiredCount += 1 }
    }

    private func makeStore(maxLiveWebViews: Int = 4) -> IPadTabStore {
        IPadTabStore(
            maxLiveWebViews: maxLiveWebViews,
            editorDocumentFactory: { EditorDocument($0, local: { nil }) }
        )
    }

    private func makeState(
        path: String? = nil,
        title: String? = nil,
        dirty: Bool = false,
        status: String? = "idle",
        language: String? = "typescript"
    ) -> PageState {
        var s = PageState()
        s.backend = PageState.Backend(label: "Local", detail: "")
        s.path = path
        s.title = title
        s.dirty = dirty
        s.status = status
        s.kernelLanguage = language
        return s
    }

    // MARK: - Opening, Focusing & Grouping

    func testFirstNotebookReusesBlankStartTabAndSecondOpensNewTab() {
        let store = makeStore()
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertFalse(store.showsTabStrip)
        XCTAssertFalse(store.canCloseActiveTab)

        let initialID = store.selectedID
        let firstID = store.openNotebook(path: "Ganymede/alpha.ipynb", place: .thisDevice)
        XCTAssertEqual(firstID, initialID, "Opening first notebook reuses the initial blank start tab")
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertTrue(store.showsTabStrip)
        XCTAssertTrue(store.canCloseActiveTab)

        let secondID = store.openNotebook(path: "Ganymede/beta.ipynb", place: .thisDevice)
        XCTAssertNotEqual(secondID, firstID)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.selectedID, secondID)

        // Opening alpha again focuses the existing tab rather than duplicating.
        let refocused = store.openNotebook(path: "/Ganymede/alpha.ipynb", place: .thisDevice)
        XCTAssertEqual(refocused, firstID)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.selectedID, firstID)
    }

    func testDocumentAndMachineGroupingAndEditorTabs() {
        let store = makeStore()
        let nbID = store.openNotebook(path: "Ganymede/a.ipynb", place: .thisDevice)
        let machineID = store.openPlace(.machine("studio"), machineName: "Studio Mac")
        let editorID = store.openEditor(request: EditorRequest(path: "Ganymede/notes.md", place: .thisDevice))
        let consoleID = store.openConsole(folder: "Ganymede", place: .thisDevice)

        // Document tabs stay grouped before machine tabs.
        XCTAssertEqual(store.sessions.map(\.id), [nbID, editorID, consoleID, machineID])
        XCTAssertEqual(store.openThisDeviceEditorPaths, ["Ganymede/notes.md"])

        // Re-opening the same editor focuses it without duplicating.
        let refocusedEditor = store.openEditor(request: EditorRequest(path: "Ganymede/notes.md", place: .thisDevice))
        XCTAssertEqual(refocusedEditor, editorID)
        XCTAssertEqual(store.sessions.count, 4)

        let descriptors = store.descriptors(machineNameResolver: { $0 == .machine("studio") ? "Studio Mac" : nil })
        XCTAssertEqual(descriptors.map(\.kind), [.notebook, .editor, .notebook, .machine])
        XCTAssertEqual(descriptors[1].title, "notes.md")
        XCTAssertEqual(descriptors[2].badge?.code, "SQL")
        XCTAssertEqual(descriptors[3].title, "Studio Mac")
        XCTAssertEqual(descriptors[3].topEdgeTone, .blue)
    }

    // MARK: - Closing Tabs

    func testCloseLastRealTabResetsToNonCloseableBlankStartTab() {
        let store = makeStore()
        let firstID = store.openNotebook(path: "Ganymede/only.ipynb", place: .thisDevice)
        let spy = SpyWebViewStore()
        store.activePageTab?.webViewStore = spy

        XCTAssertTrue(store.canClose(id: firstID))
        store.closeTab(firstID)

        XCTAssertEqual(spy.retiredCount, 1)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertNotEqual(store.selectedID, firstID)
        XCTAssertTrue(store.sessions[0].isBlankStartTab)
        XCTAssertFalse(store.canCloseActiveTab)
        XCTAssertFalse(store.showsTabStrip)

        // Closing the lone blank tab is a no-op.
        let blankID = store.selectedID
        store.closeTab(blankID)
        XCTAssertEqual(store.selectedID, blankID)
        XCTAssertEqual(store.sessions.count, 1)
    }

    func testCloseActiveTabSelectsNeighborAndCloseOthersRetiresSiblings() {
        let store = makeStore()
        let a = store.openNotebook(path: "Ganymede/a.ipynb", place: .thisDevice)
        let b = store.openNotebook(path: "Ganymede/b.ipynb", place: .thisDevice)
        let c = store.openNotebook(path: "Ganymede/c.ipynb", place: .thisDevice)

        let spyA = SpyWebViewStore()
        let spyB = SpyWebViewStore()
        let spyC = SpyWebViewStore()
        store.session(id: a)?.pageTab?.webViewStore = spyA
        store.session(id: b)?.pageTab?.webViewStore = spyB
        store.session(id: c)?.pageTab?.webViewStore = spyC

        store.select(b)
        store.closeTab(b)
        XCTAssertEqual(spyB.retiredCount, 1)
        XCTAssertEqual(store.selectedID, c)
        XCTAssertEqual(store.sessions.map(\.id), [a, c])

        store.closeOtherTabs(keeping: a)
        XCTAssertEqual(spyC.retiredCount, 1)
        XCTAssertEqual(spyA.retiredCount, 0)
        XCTAssertEqual(store.sessions.map(\.id), [a])
        XCTAssertEqual(store.selectedID, a)
    }

    func testSelectNextAndPreviousWrapAround() {
        let store = makeStore()
        let a = store.openNotebook(path: "Ganymede/a.ipynb", place: .thisDevice)
        let b = store.openNotebook(path: "Ganymede/b.ipynb", place: .thisDevice)
        let c = store.openNotebook(path: "Ganymede/c.ipynb", place: .thisDevice)

        XCTAssertEqual(store.selectedID, c)
        store.selectNext()
        XCTAssertEqual(store.selectedID, a)
        store.selectPrevious()
        XCTAssertEqual(store.selectedID, c)
        store.selectPrevious()
        XCTAssertEqual(store.selectedID, b)
    }

    // MARK: - Bounded LRU Live WebView Pool & Memory Pressure

    func testLRUEvictionRespectsPoolLimitAndPreservesDirtyAndBusyPriority() {
        let store = makeStore(maxLiveWebViews: 2)
        let a = store.openNotebook(path: "Ganymede/a.ipynb", place: .thisDevice)
        let b = store.openNotebook(path: "Ganymede/b.ipynb", place: .thisDevice)

        let spyA = SpyWebViewStore()
        let spyB = SpyWebViewStore()
        store.session(id: a)?.pageTab?.webViewStore = spyA
        store.session(id: b)?.pageTab?.webViewStore = spyB

        // Opening a 3rd tab evicts A (oldest LRU).
        let c = store.openNotebook(path: "Ganymede/c.ipynb", place: .thisDevice)
        XCTAssertEqual(store.hydratedCount, 2)
        XCTAssertFalse(store.session(id: a)?.pageTab?.isHydrated ?? true)
        XCTAssertEqual(spyA.retiredCount, 1)
        XCTAssertTrue(store.session(id: b)?.pageTab?.isHydrated ?? false)
        XCTAssertTrue(store.session(id: c)?.pageTab?.isHydrated ?? false)

        // Mark B dirty: re-selecting A must not evict dirty B, so C is evicted instead.
        store.session(id: b)?.pageTab?.page.update(makeState(path: "Ganymede/b.ipynb", dirty: true))
        let spyC = SpyWebViewStore()
        store.session(id: c)?.pageTab?.webViewStore = spyC

        store.select(a)
        XCTAssertEqual(store.hydratedCount, 2)
        XCTAssertTrue(store.session(id: a)?.pageTab?.isHydrated ?? false)
        XCTAssertTrue(store.session(id: b)?.pageTab?.isHydrated ?? false, "Dirty background tab must not be evicted")
        XCTAssertFalse(store.session(id: c)?.pageTab?.isHydrated ?? true)
        XCTAssertEqual(spyC.retiredCount, 1)
    }

    func testLRUEvictionPrefersIdleTabOverBusyTab() {
        let store = makeStore(maxLiveWebViews: 2)
        let busyTab = store.openNotebook(path: "Ganymede/busy.ipynb", place: .thisDevice)
        store.session(id: busyTab)?.pageTab?.page.update(
            makeState(path: "Ganymede/busy.ipynb", dirty: false, status: "busy")
        )
        let idleTab = store.openNotebook(path: "Ganymede/idle.ipynb", place: .thisDevice)
        store.session(id: idleTab)?.pageTab?.page.update(
            makeState(path: "Ganymede/idle.ipynb", dirty: false, status: "idle")
        )

        // Even though busyTab is older than idleTab, idleTab is evicted first.
        _ = store.openNotebook(path: "Ganymede/third.ipynb", place: .thisDevice)
        XCTAssertTrue(store.session(id: busyTab)?.pageTab?.isHydrated ?? false)
        XCTAssertFalse(store.session(id: idleTab)?.pageTab?.isHydrated ?? true)
    }

    func testMemoryWarningHibernatesCleanBackgroundTabsOnly() {
        let store = makeStore(maxLiveWebViews: 4)
        let cleanBg = store.openNotebook(path: "Ganymede/clean.ipynb", place: .thisDevice)
        let dirtyBg = store.openNotebook(path: "Ganymede/dirty.ipynb", place: .thisDevice)
        let active = store.openNotebook(path: "Ganymede/active.ipynb", place: .thisDevice)

        store.session(id: dirtyBg)?.pageTab?.page.update(makeState(path: "Ganymede/dirty.ipynb", dirty: true))
        let spyClean = SpyWebViewStore()
        let spyDirty = SpyWebViewStore()
        let spyActive = SpyWebViewStore()
        store.session(id: cleanBg)?.pageTab?.webViewStore = spyClean
        store.session(id: dirtyBg)?.pageTab?.webViewStore = spyDirty
        store.session(id: active)?.pageTab?.webViewStore = spyActive

        store.hibernateBackgroundTabs(preservingDirty: true)

        XCTAssertFalse(store.session(id: cleanBg)?.pageTab?.isHydrated ?? true)
        XCTAssertEqual(spyClean.retiredCount, 1)
        XCTAssertTrue(store.session(id: dirtyBg)?.pageTab?.isHydrated ?? false)
        XCTAssertEqual(spyDirty.retiredCount, 0)
        XCTAssertTrue(store.session(id: active)?.pageTab?.isHydrated ?? false)
        XCTAssertEqual(spyActive.retiredCount, 0)
    }

    func testBackgroundProcessTerminationHibernatesOnlyBackgroundTabs() {
        let store = makeStore()
        let bg = store.openNotebook(path: "Ganymede/bg.ipynb", place: .thisDevice)
        let fg = store.openNotebook(path: "Ganymede/fg.ipynb", place: .thisDevice)

        store.noteWebContentProcessTerminated(tabID: fg)
        XCTAssertTrue(store.session(id: fg)?.pageTab?.isHydrated ?? false)

        store.noteWebContentProcessTerminated(tabID: bg)
        XCTAssertFalse(store.session(id: bg)?.pageTab?.isHydrated ?? true)
    }

    // MARK: - File Move & Delete Synchronization

    func testFileRenameAndDeleteSyncAcrossLiveAndHibernatedTabs() {
        let store = makeStore(maxLiveWebViews: 1)
        let first = store.openNotebook(path: "Ganymede/old.ipynb", place: .thisDevice)
        let second = store.openNotebook(path: "Ganymede/keep.ipynb", place: .thisDevice)
        let editor = store.openEditor(request: EditorRequest(path: "Ganymede/readme.md", place: .thisDevice))

        XCTAssertFalse(store.session(id: first)?.pageTab?.isHydrated ?? true)

        // Rename updates hibernated tab target so re-hydrating loads the new path.
        store.handleFileMoved(from: "Ganymede/old.ipynb", to: "Ganymede/renamed.ipynb", in: .thisDevice)
        XCTAssertEqual(store.session(id: first)?.pageTab?.target, .notebook(path: "Ganymede/renamed.ipynb", place: .thisDevice))

        // Re-hydrating refreshes loadedTarget to the renamed path.
        store.select(first)
        XCTAssertEqual(store.session(id: first)?.pageTab?.loadedTarget, .notebook(path: "Ganymede/renamed.ipynb", place: .thisDevice))

        // Deleting removes matching notebook and editor tabs.
        store.handleFileMoved(from: "Ganymede/renamed.ipynb", to: nil, in: .thisDevice)
        store.handleFileMoved(from: "Ganymede/readme.md", to: nil, in: .thisDevice)
        XCTAssertEqual(store.sessions.map(\.id), [second])
        XCTAssertNil(store.session(id: editor))
    }

    // MARK: - URL Building, Restoration & Narrow Folding

    func testTargetPageURLs() {
        let server = URL(string: "http://127.0.0.1:8888/?token=abc")!

        let nbURL = IPadTabTarget.notebook(path: "Ganymede/a+b.ipynb", place: .thisDevice)
            .pageURL(server: server, nativeChrome: true)
        XCTAssertTrue(nbURL.absoluteString.contains("token=abc"))
        XCTAssertTrue(nbURL.absoluteString.contains("open=Ganymede/a%2Bb.ipynb"))
        XCTAssertTrue(nbURL.absoluteString.contains("chrome=native"))

        let sessionID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let consoleURL = IPadTabTarget.console(folder: "Ganymede", sessionID: sessionID, place: .thisDevice)
            .pageURL(server: server, nativeChrome: true)
        XCTAssertTrue(consoleURL.absoluteString.contains("console=duckdb"))
        XCTAssertTrue(consoleURL.absoluteString.contains("session=11111111-2222-3333-4444-555555555555"))

        let machineURL = IPadTabTarget.machine(place: .machine("studio"), folder: "work")
            .pageURL(server: server, nativeChrome: true, machineName: "Studio Mac")
        XCTAssertTrue(machineURL.absoluteString.contains("machine=studio"))
        XCTAssertTrue(machineURL.absoluteString.contains("dir=work"))
    }

    func testRestorableTabSetRoundTripHydratesOnlySelectedTab() {
        let store = makeStore()
        _ = store.openNotebook(path: "Ganymede/one.ipynb", place: .thisDevice)
        let two = store.openNotebook(path: "Ganymede/two.ipynb", place: .thisDevice)
        store.session(id: two)?.pageTab?.page.update(
            makeState(path: "Ganymede/two.ipynb", title: "Second Notebook", language: "python")
        )
        _ = store.openEditor(request: EditorRequest(path: "Ganymede/script.py", place: .thisDevice))
        store.select(two)

        let encoded = store.restorableTabSet.encoded()
        let decoded = IPadRestorableTabSet(saved: encoded)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.tabs.count, 3)
        XCTAssertEqual(decoded?.selectedIndex, 1)

        let fresh = makeStore()
        fresh.restore(from: decoded!)
        XCTAssertEqual(fresh.sessions.count, 3)
        XCTAssertEqual(fresh.hydratedCount, 1, "Only the selected tab should hydrate immediately on launch")
        XCTAssertTrue(fresh.activePageTab?.isHydrated ?? false)
        XCTAssertEqual(fresh.activePageTab?.cachedTitle, "Second Notebook")
        XCTAssertEqual(fresh.activePageTab?.cachedLanguage, "python")
    }

    func testDescriptorLayoutFoldsBelow600pt() {
        let store = makeStore()
        _ = store.openNotebook(path: "Ganymede/a.ipynb", place: .thisDevice)
        _ = store.openNotebook(path: "Ganymede/b.ipynb", place: .thisDevice)
        _ = store.openPlace(.machine("studio"), machineName: "Studio Mac")

        let descriptors = store.descriptors(machineNameResolver: { $0 == .machine("studio") ? "Studio Mac" : nil })

        let wide = IPadTabStore.layout(tabs: descriptors, availableWidth: 820)
        XCTAssertFalse(wide.isFolded)
        XCTAssertEqual(wide.visibleTabs.count, 3)

        let narrow = IPadTabStore.layout(tabs: descriptors, availableWidth: 520)
        XCTAssertTrue(narrow.isFolded)
        XCTAssertEqual(narrow.visibleTabs.count, 1)
        XCTAssertEqual(narrow.foldedCount, 2)
        XCTAssertEqual(narrow.foldedMenuTitle, "+2 tabs")
    }

    func testClosingTabPromptCopy() {
        let failed = BlockedSwitchPrompt(
            id: UUID(),
            attempt: 1,
            notebookName: "analysis.ipynb",
            timedOut: false,
            action: .closingTab
        )
        XCTAssertEqual(failed.title, "Save “analysis.ipynb” before closing?")
        XCTAssertEqual(failed.discardButtonTitle, "Close Without Saving")
        XCTAssertTrue(failed.message.contains("Closing this tab"))

        let timedOut = BlockedSwitchPrompt(
            id: UUID(),
            attempt: 1,
            notebookName: "analysis.ipynb",
            timedOut: true,
            action: .closingTab
        )
        XCTAssertTrue(timedOut.message.contains("didn’t answer in time"))
    }
}
