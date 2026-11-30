#if os(macOS)
import AppKit
import SwiftUI

/// Hosts a SwiftUI popover view in an `NSPopover` anchored to a macOS toolbar
/// item so it stays open across toolbar status changes, ignores offscreen
/// toolbar copies (`window == nil`), anchors to and hit-tests the full toolbar
/// item pill when onscreen, and falls back to
/// `NSPopover.show(relativeTo: NSToolbarItem)` when the item is in toolbar
/// overflow (#892, #919, #1070).
@MainActor
final class KernelPopoverPresenter: NSObject, NSPopoverDelegate {
    enum PresentationTarget {
        case view(NSView, parent: NSWindow, hitTarget: NSView)
        case toolbarItem(NSToolbarItem, parent: NSWindow)

        var parentWindow: NSWindow {
            switch self {
            case .view(_, let parent, _), .toolbarItem(_, let parent):
                return parent
            }
        }
    }

    private struct WeakView {
        weak var view: NSView?
    }

    private var anchorViews: [WeakView] = []
    private weak var lastToolbarItem: NSToolbarItem?
    private weak var lastWindow: NSWindow?
    private weak var activeHitTarget: NSView?
    private var popover: NSPopover?
    private var monitor: Any?
    private var closeObserver: NSObjectProtocol?

    var isShown: Bool { popover?.isShown == true }

    /// Records an `AnchorView` instance created by `KernelPopoverAnchorReader`.
    /// On macOS 26+, SwiftUI/AppKit toolbars maintain offscreen copies of a
    /// toolbar button's label (`window == nil`) alongside the live onscreen
    /// view and update those offscreen copies after the live view. Tracking
    /// weak references to all candidates lets `resolvedAnchorView()` pick the
    /// live attached view instead of letting an offscreen copy overwrite a
    /// single anchor pointer.
    func registerAnchor(_ view: NSView) {
        anchorViews.removeAll { $0.view == nil || $0.view === view }
        if view.window != nil {
            anchorViews.append(WeakView(view: view))
            rememberToolbarContext(for: view)
        } else {
            anchorViews.insert(WeakView(view: view), at: 0)
        }
    }

    /// Picks the best currently attached `AnchorView`, ignoring offscreen or
    /// detached copies whose `window` is `nil`.
    func resolvedAnchorView() -> NSView? {
        anchorViews.removeAll { $0.view == nil }
        let windowed = anchorViews.compactMap(\.view).filter { $0.window != nil }
        return windowed.last(where: {
            $0.window?.isVisible == true && !$0.isHiddenOrHasHiddenAncestor
                && $0.bounds.width > 0 && $0.bounds.height > 0
        })
            ?? windowed.last(where: {
                !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
            })
            ?? windowed.last(where: { !$0.isHiddenOrHasHiddenAncestor })
            ?? windowed.last
    }

    /// Resolves the onscreen anchor (preferring the enclosing visible
    /// `NSToolbarItem.view` so the popover aligns with and hit-tests the full
    /// toolbar pill) or falls back to the item itself when overflowed.
    func resolvePresentationTarget() -> PresentationTarget? {
        if let anchor = resolvedAnchorView(), let parent = anchor.window {
            if let item = visibleToolbarItem(containing: anchor, in: parent) {
                lastToolbarItem = item
                lastWindow = parent
                if let itemView = item.view,
                   itemView.window === parent,
                   !itemView.isHiddenOrHasHiddenAncestor,
                   itemView.bounds.width > 0,
                   itemView.bounds.height > 0 {
                    return .view(itemView, parent: parent, hitTarget: itemView)
                }
                return .toolbarItem(item, parent: parent)
            }
            rememberToolbarContext(for: anchor)
            return .view(anchor, parent: parent, hitTarget: anchor)
        }

        if let item = lastToolbarItem,
           let parent = lastWindow,
           parent.isVisible,
           let toolbar = parent.toolbar,
           item.toolbar === toolbar,
           toolbar.items.contains(where: { $0 === item }) {
            return .toolbarItem(item, parent: parent)
        }
        return nil
    }

    @discardableResult
    func toggle<Content: View>(
        animates: Bool = !UITestHarness.isActive,
        @ViewBuilder content: (@escaping () -> Void) -> Content
    ) -> Bool {
        if isShown {
            close()
            return false
        }
        return show(animates: animates, content: content)
    }

    @discardableResult
    func show<Content: View>(
        animates: Bool = !UITestHarness.isActive,
        @ViewBuilder content: (@escaping () -> Void) -> Content
    ) -> Bool {
        close()
        guard let target = resolvePresentationTarget() else { return false }

        let root = content { [weak self] in
            self?.close()
        }
        let hostingController = NSHostingController(rootView: root)
        hostingController.sizingOptions = .preferredContentSize

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = animates
        popover.delegate = self
        popover.contentViewController = hostingController
        self.popover = popover

        switch target {
        case .view(let anchor, _, let hitTarget):
            activeHitTarget = hitTarget
            let edge: NSRectEdge = anchor.isFlipped ? .maxY : .minY
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
        case .toolbarItem(let item, _):
            activeHitTarget = item.view
            popover.show(relativeTo: item)
        }

        guard popover.isShown else {
            cleanup(closing: popover)
            return false
        }

        let parent = target.parentWindow
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: parent,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let popover = self.popover, popover.isShown else { return event }
                if event.type == .keyDown, event.keyCode == 53 {
                    self.close()
                    return nil
                }
                if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    if self.isEventInsidePopover(event, popover: popover) {
                        return event
                    }
                    if self.isEventOnToggleTarget(event) {
                        return event
                    }
                    self.close()
                }
                return event
            }
        }
        return true
    }

    func isEventInsidePopover(_ event: NSEvent, popover: NSPopover) -> Bool {
        guard let popWindow = popover.contentViewController?.view.window,
              let eventWindow = event.window else { return false }
        return eventWindow === popWindow
            || popWindow.childWindows?.contains(eventWindow) == true
            || eventWindow.sheetParent === popWindow
    }

    func isEventOnToggleTarget(_ event: NSEvent) -> Bool {
        guard let eventWindow = event.window else { return false }
        return isPointOnToggleTarget(event.locationInWindow, in: eventWindow)
    }

    func isPointOnToggleTarget(_ windowPoint: NSPoint, in window: NSWindow) -> Bool {
        let hitTarget: NSView? = if let active = activeHitTarget, active.window != nil {
            active
        } else {
            resolvedAnchorView()
        }
        guard let hitTarget,
              let targetWindow = hitTarget.window,
              window === targetWindow else { return false }
        let pt = hitTarget.convert(windowPoint, from: nil)
        return hitTarget.bounds.contains(pt)
    }

    func close() {
        let current = popover
        cleanup(closing: current)
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard let closed = notification.object as? NSPopover, closed === self.popover else { return }
            cleanup(closing: nil)
        }
    }

    private func cleanup(closing current: NSPopover?) {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
        activeHitTarget = nil
        popover = nil
        if let current {
            current.delegate = nil
            if current.isShown {
                current.close()
            }
            current.contentViewController = nil
        }
    }

    private func rememberToolbarContext(for view: NSView) {
        guard let window = view.window else { return }
        lastWindow = window
        if let item = toolbarItem(containing: view, in: window) {
            lastToolbarItem = item
        }
    }

    private func visibleToolbarItem(containing view: NSView, in window: NSWindow) -> NSToolbarItem? {
        window.toolbar?.visibleItems?.first { item in
            guard let itemView = item.view else { return false }
            return view.isDescendant(of: itemView)
        }
    }

    private func toolbarItem(containing view: NSView, in window: NSWindow) -> NSToolbarItem? {
        visibleToolbarItem(containing: view, in: window)
            ?? window.toolbar?.items.first { item in
                guard let itemView = item.view else { return false }
                return view.isDescendant(of: itemView)
            }
    }
}

/// Captures each underlying `NSView` created for a SwiftUI toolbar button's
/// label (both the live onscreen view and any offscreen copies SwiftUI/AppKit
/// maintains) and forwards them to `KernelPopoverPresenter.registerAnchor(_:)`.
struct KernelPopoverAnchorReader: NSViewRepresentable {
    let onView: (NSView) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onView = onView
        onView(view)
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.onView = onView
        onView(nsView)
    }

    final class AnchorView: NSView {
        var onView: ((NSView) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onView?(self)
        }
    }
}
#endif
