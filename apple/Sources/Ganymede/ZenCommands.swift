import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The front window's Zen mode and toolbar, for the View menu items (#1173):
/// whether each is on, and how to toggle it. The Mac window and the iPad
/// scene each publish one as a focused scene value.
struct ZenToggles {
    var zen: Bool
    var toolbarShown: Bool
    var toggleZen: () -> Void
    var toggleToolbar: () -> Void
}

private struct ZenTogglesKey: FocusedValueKey {
    typealias Value = ZenToggles
}

extension FocusedValues {
    var zenToggles: ZenToggles? {
        get { self[ZenTogglesKey.self] }
        set { self[ZenTogglesKey.self] = newValue }
    }
}

/// View › Enter / Exit Zen Mode (⌃⌘Z).
struct ZenModeCommand: View {
    @FocusedValue(\.zenToggles) private var toggles

    var body: some View {
        Button(ZenMenu.zenTitle(inZen: toggles?.zen == true)) { toggles?.toggleZen() }
            .keyboardShortcut("z", modifiers: [.control, .command])
            .disabled(toggles == nil)
    }
}

/// View › Show / Hide Toolbar (⌥⌘T). On the Mac it replaces the system's
/// own item, which the window's toolbar would otherwise add with the same
/// key. A window that isn't a notebook window (Terminal, an editor, the API
/// reference) publishes no toggles, so the item does what the system's did
/// there: toggles the key window's own toolbar, and is disabled with none.
struct ToolbarToggleCommand: View {
    @FocusedValue(\.zenToggles) private var toggles

    var body: some View {
        #if os(macOS)
        let window = NSApp.keyWindow
        let shown = toggles?.toolbarShown ?? (window?.toolbar?.isVisible ?? true)
        Button(ZenMenu.toolbarTitle(shown: shown)) {
            if let toggles {
                toggles.toggleToolbar()
            } else {
                NSApp.keyWindow?.toggleToolbarShown(nil)
            }
        }
        .keyboardShortcut("t", modifiers: [.command, .option])
        .disabled(toggles == nil && window?.toolbar == nil)
        #else
        Button(ZenMenu.toolbarTitle(shown: toggles?.toolbarShown ?? true)) { toggles?.toggleToolbar() }
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(toggles == nil)
        #endif
    }
}
