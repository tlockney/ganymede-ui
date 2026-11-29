import XCTest

@MainActor
final class InspectorControllerTests: XCTestCase {
    func testShowsAndHides() {
        let inspector = InspectorController()
        XCTAssertFalse(inspector.isShown)
        inspector.toggle()
        XCTAssertTrue(inspector.isShown)
        XCTAssertEqual(inspector.tab, .outline)
        inspector.toggle()
        XCTAssertFalse(inspector.isShown)
    }

    func testShowsATab() {
        let inspector = InspectorController()
        inspector.show(.variables)
        XCTAssertTrue(inspector.isShown)
        XCTAssertEqual(inspector.tab, .variables)
    }

    func testAsksForVariablesOnlyWhileShowingThem() {
        let inspector = InspectorController()
        inspector.tab = .variables
        XCTAssertFalse(inspector.wantsVariables, "hidden")
        inspector.isShown = true
        XCTAssertTrue(inspector.wantsVariables)
        inspector.tab = .outline
        XCTAssertFalse(inspector.wantsVariables, "on the Outline")
    }

    func testKeepsItsWidthWithinLimits() {
        let inspector = InspectorController()
        XCTAssertEqual(inspector.width, InspectorController.defaultWidth)
        inspector.resize(to: 100, available: 1200)
        XCTAssertEqual(inspector.width, InspectorController.minWidth)
        inspector.resize(to: 900, available: 1200)
        XCTAssertEqual(inspector.width, InspectorController.maxWidth)
        // A narrow window leaves the notebook its room.
        inspector.resize(to: 400, available: 700)
        XCTAssertEqual(inspector.width, 700 - InspectorController.notebookRoom)
        // Never under the minimum, however narrow.
        inspector.resize(to: 400, available: 300)
        XCTAssertEqual(inspector.width, InspectorController.minWidth)
        inspector.resize(to: 300, available: .infinity)
        XCTAssertEqual(inspector.width, 300)
    }

    func testTabsKeepTheirStoredNames() {
        // `@SceneStorage("inspector.tab")` keeps the raw value.
        XCTAssertEqual(InspectorTab(rawValue: "variables"), .variables)
        XCTAssertEqual(InspectorTab(rawValue: "outline"), .outline)
        XCTAssertNil(InspectorTab(rawValue: "agent"))
    }

    // MARK: Only on a notebook tab (#729)

    private func state(path: String?) -> PageState {
        var state = PageState()
        state.path = path
        return state
    }

    func testAnUnavailableInspectorKeepsTheChoiceAndStaysOffScreen() {
        let inspector = InspectorController()
        inspector.show(.variables)
        XCTAssertTrue(inspector.isVisible)
        XCTAssertTrue(inspector.wantsVariables)
        // A console tab: hidden, and the page isn't asked for variables.
        inspector.available = false
        XCTAssertTrue(inspector.isShown, "the choice is kept for the notebook tab")
        XCTAssertFalse(inspector.isVisible)
        XCTAssertFalse(inspector.wantsVariables)
        // Back on a notebook it comes back as it was.
        inspector.available = true
        XCTAssertTrue(inspector.isVisible)
        XCTAssertEqual(inspector.tab, .variables)
    }

    func testAnInspectorThatWasHiddenStaysHiddenOnANotebook() {
        let inspector = InspectorController()
        inspector.available = true
        XCTAssertFalse(inspector.isVisible)
    }

    func testOnlyANotebookTabHasAnInspector() {
        let notebook = WindowTarget.file(URL(fileURLWithPath: "/tmp/a.ipynb"))
        let console = WindowTarget.console(folder: URL(fileURLWithPath: "/tmp", isDirectory: true), id: UUID())
        let folder = WindowTarget.folder(URL(fileURLWithPath: "/tmp", isDirectory: true))
        func shows(_ state: PageState, _ reported: Bool, _ target: WindowTarget) -> Bool {
            InspectorController.showsNotebook(state: state, pageReported: reported, target: target)
        }
        // Once the page has posted its state, it says.
        XCTAssertTrue(shows(state(path: "tmp/a.ipynb"), true, notebook))
        XCTAssertFalse(shows(state(path: nil), true, folder), "the start screen")
        XCTAssertFalse(shows(state(path: nil), true, console))
        XCTAssertFalse(shows(state(path: "tmp/data.csv"), true, notebook), "a data file")
        // The state wins over the target, which follows the page late.
        XCTAssertFalse(shows(state(path: nil), true, notebook))
    }

    func testAWindowOpenedOnANotebookKeepsItsInspectorWhileThePageLoads() {
        let loading = PageState()
        func shows(_ target: WindowTarget) -> Bool {
            InspectorController.showsNotebook(state: loading, pageReported: false, target: target)
        }
        XCTAssertTrue(shows(.file(URL(fileURLWithPath: "/tmp/a.ipynb"))))
        XCTAssertFalse(shows(.file(URL(fileURLWithPath: "/tmp/data.CSV"))))
        XCTAssertFalse(shows(.file(URL(fileURLWithPath: "/tmp/data.parquet"))))
        XCTAssertFalse(shows(.folder(URL(fileURLWithPath: "/tmp", isDirectory: true))))
        XCTAssertFalse(shows(.console(folder: URL(fileURLWithPath: "/tmp", isDirectory: true), id: UUID())))
    }

    // MARK: Native Command Palette routing & fill-aware variable polling (#249, #276)

    func testInspectorTabParsesMessageBody() {
        XCTAssertEqual(InspectorTab(message: "outline"), .outline)
        XCTAssertEqual(InspectorTab(message: "variables"), .variables)
        XCTAssertNil(InspectorTab(message: "agent"))
        XCTAssertNil(InspectorTab(message: ""))
        XCTAssertNil(InspectorTab(message: 42))
    }

    func testToggleTabShowsSwitchesHidesAndRestoresFoldedLayout() {
        let inspector = InspectorController()
        var layout = WindowLayout()

        // Hidden -> shows on .variables.
        inspector.toggle(.variables, in: &layout)
        XCTAssertTrue(inspector.isShown)
        XCTAssertEqual(inspector.tab, .variables)
        XCTAssertNil(layout.filled)

        // Shown on .variables -> hides.
        inspector.toggle(.variables, in: &layout)
        XCTAssertFalse(inspector.isShown)

        // Shown on .outline -> switches to .variables without hiding.
        inspector.show(.outline)
        inspector.toggle(.variables, in: &layout)
        XCTAssertTrue(inspector.isShown)
        XCTAssertEqual(inspector.tab, .variables)

        // Folded behind a filled notebook -> restores layout and keeps .variables visible.
        layout.toggle(.notebook)
        XCTAssertTrue(layout.folds(.inspector))
        inspector.toggle(.variables, in: &layout)
        XCTAssertNil(layout.filled)
        XCTAssertTrue(inspector.isShown)
        XCTAssertEqual(inspector.tab, .variables)

        // Filled with the inspector itself on .variables -> hides and restores layout.
        layout.toggle(.inspector)
        inspector.toggle(.variables, in: &layout)
        XCTAssertFalse(inspector.isShown)
        XCTAssertNil(layout.filled)

        // Unavailable (e.g. non-notebook tab) -> no-op.
        inspector.available = false
        inspector.toggle(.variables, in: &layout)
        XCTAssertFalse(inspector.isShown)
    }

    func testWantsVariablesStopsWhenFoldedUnderFilledArea() {
        let inspector = InspectorController()
        var layout = WindowLayout()
        inspector.show(.variables)

        XCTAssertTrue(inspector.wantsVariables(showsNotebook: true, in: layout))
        XCTAssertFalse(inspector.wantsVariables(showsNotebook: false, in: layout))

        // Filling the window with notebook or panel folds the inspector -> stop polling.
        layout.toggle(.notebook)
        XCTAssertFalse(inspector.wantsVariables(showsNotebook: true, in: layout))

        layout.toggle(.panel)
        XCTAssertFalse(inspector.wantsVariables(showsNotebook: true, in: layout))

        // Filling with the inspector itself keeps variables active.
        layout.toggle(.inspector)
        XCTAssertTrue(inspector.wantsVariables(showsNotebook: true, in: layout))

        // Switching to Outline stops polling even while filling.
        inspector.tab = .outline
        XCTAssertFalse(inspector.wantsVariables(showsNotebook: true, in: layout))

        // Restoring with Variables selected resumes polling.
        inspector.tab = .variables
        layout.restore()
        XCTAssertTrue(inspector.wantsVariables(showsNotebook: true, in: layout))
    }

    func testVariablesInspectionTrackerTransitionsReloadAndReset() {
        var tracker = VariablesInspectionTracker()
        XCTAssertFalse(tracker.active)
        XCTAssertNil(tracker.sync(wantsVariables: false))
        XCTAssertEqual(tracker.sync(wantsVariables: true), "on")
        XCTAssertTrue(tracker.active)
        XCTAssertNil(tracker.sync(wantsVariables: true), "no duplicate on")

        // Reload clears variables -> re-sends on while active and wanted.
        XCTAssertNil(tracker.onVariablesCleared(wantsVariables: true, variablesNil: false))
        XCTAssertEqual(tracker.onVariablesCleared(wantsVariables: true, variablesNil: true), "on")
        XCTAssertNil(tracker.onVariablesCleared(wantsVariables: false, variablesNil: true))

        // Turning off sends off once.
        XCTAssertEqual(tracker.sync(wantsVariables: false), "off")
        XCTAssertFalse(tracker.active)
        XCTAssertNil(tracker.sync(wantsVariables: false))
        XCTAssertNil(tracker.onVariablesCleared(wantsVariables: true, variablesNil: true))

        // Reset clears active state silently (e.g. when discarding a page on place switch).
        XCTAssertEqual(tracker.sync(wantsVariables: true), "on")
        tracker.reset()
        XCTAssertFalse(tracker.active)
        XCTAssertEqual(tracker.sync(wantsVariables: true), "on")
    }

    func testVariablesInspectorMessages() {
        XCTAssertEqual(VariablesInspector.message(for: nil), "Reading variables…")
        XCTAssertEqual(
            VariablesInspector.message(for: PageState.Variables(state: "no-kernel", message: nil, rows: [])),
            "Run a cell to see its variables."
        )
        XCTAssertEqual(
            VariablesInspector.message(for: PageState.Variables(state: "unsupported", message: nil, rows: [])),
            "This kernel can’t list variables."
        )
        XCTAssertEqual(
            VariablesInspector.message(for: PageState.Variables(state: "error", message: "boom", rows: [])),
            "Couldn’t read the variables: boom"
        )
        XCTAssertEqual(
            VariablesInspector.message(for: PageState.Variables(state: "ready", message: nil, rows: [])),
            "No variables yet."
        )
    }
}
