import Foundation
import Observation

/// What the Mac window's right inspector shows (#249).
enum InspectorTab: String, CaseIterable, Identifiable {
    case outline, variables

    var id: String { rawValue }

    var title: String {
        switch self {
        case .outline: "Outline"
        case .variables: "Variables"
        }
    }

    var systemImage: String {
        switch self {
        case .outline: "list.bullet.indent"
        case .variables: "x.squareroot"
        }
    }

    /// A tab the page names (`inspector` message, `showNativeInspector` in
    /// `native.ts`), or nil for anything else (#249, #276).
    init?(message body: Any) {
        guard let name = body as? String, let tab = InspectorTab(rawValue: name) else {
            return nil
        }
        self = tab
    }
}

/// One window's right inspector (#249, #276): whether it shows, which tab, and
/// how wide it is. The window keeps all three across launches.
@MainActor
@Observable
final class InspectorController {
    static let minWidth: Double = 220
    static let defaultWidth: Double = 280
    static let maxWidth: Double = 520
    /// Room the notebook keeps beside the inspector.
    static let notebookRoom: Double = 360

    /// What the person chose: kept across launches, and left alone while
    /// the tab has no notebook (`available`), so it comes back with one.
    var isShown = false
    /// Whether the tab shows a notebook (#729): the inspector is for one,
    /// so a console, a data file or the start screen has none. The window
    /// sets it as the page changes.
    var available = true
    var tab = InspectorTab.outline
    private(set) var width = InspectorController.defaultWidth

    /// Whether it is on screen: chosen, and the tab has a notebook.
    var isVisible: Bool { isShown && available }

    /// Whether a tab shows a notebook, as the page's state says once it
    /// has posted one (`pageReported`). Before that a window opened on a
    /// notebook counts as showing one, so the inspector doesn't flash away
    /// as the page loads.
    static func showsNotebook(state: PageState, pageReported: Bool, target: WindowTarget) -> Bool {
        if pageReported { return state.hasNotebook }
        switch target {
        case .file, .machineFile:
            return !FolderEntry.dataExtensions.contains(target.url.pathExtension.lowercased())
        default:
            return false
        }
    }

    /// ⌥⌘0: shows or hides it.
    func toggle() {
        isShown.toggle()
    }

    /// Shows it on `tab`.
    func show(_ tab: InspectorTab) {
        self.tab = tab
        isShown = true
    }

    /// Toggles `tab` from a page command such as the Command Palette's
    /// `toggle-variables` (#249, #276): hides the inspector when it is already
    /// on screen on `tab`, otherwise shows it on `tab` (restoring a fill
    /// layout that had folded it away). Does nothing when unavailable.
    func toggle(_ tab: InspectorTab, in layout: inout WindowLayout) {
        guard available else { return }
        if layout.shows(.inspector, normally: isShown) && self.tab == tab {
            isShown = false
            layout.noteChange(of: .inspector, shown: false)
        } else {
            if layout.folds(.inspector) { layout.restore() }
            show(tab)
        }
    }

    /// Sets the width, kept between `minWidth` and `maxWidth` and leaving
    /// the notebook `notebookRoom` of a window `available` wide.
    func resize(to width: Double, available: Double) {
        let most = max(Self.minWidth, min(Self.maxWidth, available - Self.notebookRoom))
        self.width = min(max(width, Self.minWidth), most)
    }

    /// Whether the page should read the variables for it: on screen, on
    /// Variables.
    var wantsVariables: Bool { isVisible && tab == .variables }

    /// Whether the page should read variables for this inspector given
    /// `showsNotebook` and the window's fill `layout` (#249, #276): stops
    /// polling while another area fills the window over a folded inspector.
    func wantsVariables(showsNotebook: Bool, in layout: WindowLayout) -> Bool {
        showsNotebook && tab == .variables && layout.shows(.inspector, normally: isShown)
    }
}

/// Tracks whether a single page (such as an iPad scene's `PageModel`) has been
/// told `inspect-variables on`, emitting `"on"` / `"off"` only on transitions
/// and re-sending `"on"` after a reload clears `state.variables` (#276).
struct VariablesInspectionTracker: Equatable {
    private(set) var active = false

    /// Syncs with `wantsVariables`, returning `"on"` or `"off"` to send to the
    /// page, or `nil` when unchanged.
    mutating func sync(wantsVariables: Bool) -> String? {
        guard wantsVariables != active else { return nil }
        active = wantsVariables
        return wantsVariables ? "on" : "off"
    }

    /// Returns `"on"` when a reloaded page forgot it was asked to inspect
    /// variables (`state.variables == nil` while still active and wanted).
    func onVariablesCleared(wantsVariables: Bool, variablesNil: Bool) -> String? {
        guard wantsVariables, active, variablesNil else { return nil }
        return "on"
    }

    /// Drops tracking without sending `"off"` when the old page is discarded
    /// (e.g. switching places on iPad).
    mutating func reset() {
        active = false
    }
}
