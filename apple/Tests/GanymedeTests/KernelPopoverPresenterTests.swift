#if os(macOS)
import AppKit
import SwiftUI
import XCTest

/// Regression coverage for `KernelPopoverPresenter` (#892, #919): macOS 26+
/// toolbars create offscreen `AnchorView` copies (`window == nil`) that run
/// `updateNSView` after the live onscreen view, so the presenter must keep
/// resolving the live attached view, avoid bricking toggle state when no
/// window is attached yet, and anchor/hit-test against the full toolbar pill.
@MainActor
final class KernelPopoverPresenterTests: XCTestCase {
    private final class SingleItemToolbarDelegate: NSObject, NSToolbarDelegate {
        let itemID = NSToolbarItem.Identifier("test-kernel-chip")
        let item: NSToolbarItem

        init(view: NSView) {
            let item = NSToolbarItem(itemIdentifier: itemID)
            item.view = view
            self.item = item
            super.init()
        }

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [itemID]
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [itemID]
        }

        func toolbar(
            _ toolbar: NSToolbar,
            itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
            willBeInsertedIntoToolbar flag: Bool
        ) -> NSToolbarItem? {
            itemIdentifier == itemID ? item : nil
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 600, height: 400),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    func testOffscreenAnchorCopiesRegisteredAfterLiveViewDoNotHijackResolution() {
        let window = makeWindow()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let liveAnchor = NSView(frame: NSRect(x: 20, y: 20, width: 184, height: 16))
        content.addSubview(liveAnchor)
        window.contentView = content

        let offscreenCopy1 = NSView(frame: .zero)
        let offscreenCopy2 = NSView(frame: .zero)

        let presenter = KernelPopoverPresenter()
        presenter.registerAnchor(liveAnchor)
        // Mirror macOS 26/27 ToolbarItem update order where offscreen copies update last.
        presenter.registerAnchor(offscreenCopy1)
        presenter.registerAnchor(offscreenCopy2)

        XCTAssertTrue(presenter.resolvedAnchorView() === liveAnchor)
    }

    func testDetachingOldAnchorFallsBackToReplacementWindowedAnchor() {
        let window = makeWindow()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let oldAnchor = NSView(frame: NSRect(x: 20, y: 20, width: 184, height: 16))
        let newAnchor = NSView(frame: NSRect(x: 20, y: 20, width: 184, height: 16))
        content.addSubview(oldAnchor)
        content.addSubview(newAnchor)
        window.contentView = content

        let presenter = KernelPopoverPresenter()
        presenter.registerAnchor(oldAnchor)
        presenter.registerAnchor(newAnchor)

        // Simulate AppKit detaching the replaced view and firing viewDidMoveToWindow() with window == nil.
        oldAnchor.removeFromSuperview()
        presenter.registerAnchor(oldAnchor)

        XCTAssertTrue(presenter.resolvedAnchorView() === newAnchor)
    }

    func testFailedToggleWithoutWindowedAnchorDoesNotBrickLaterClicks() {
        let presenter = KernelPopoverPresenter()
        defer { presenter.close() }

        let offscreen = NSView(frame: .zero)
        presenter.registerAnchor(offscreen)

        // Clicking while no windowed anchor exists must fail cleanly without sticking open.
        XCTAssertFalse(presenter.toggle(animates: false) { _ in Text("Kernel") })
        XCTAssertFalse(presenter.isShown)
        XCTAssertFalse(presenter.toggle(animates: false) { _ in Text("Kernel") })
        XCTAssertFalse(presenter.isShown)

        // Once a live anchor attaches to a window, toggling opens, closes, and re-opens.
        let window = makeWindow()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let liveAnchor = NSView(frame: NSRect(x: 40, y: 300, width: 184, height: 16))
        content.addSubview(liveAnchor)
        window.contentView = content
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        presenter.registerAnchor(liveAnchor)
        presenter.registerAnchor(offscreen)

        XCTAssertTrue(presenter.toggle(animates: false) { _ in Text("Kernel").padding() })
        XCTAssertTrue(presenter.isShown)

        XCTAssertFalse(presenter.toggle(animates: false) { _ in Text("Kernel").padding() })
        XCTAssertFalse(presenter.isShown)

        XCTAssertTrue(presenter.toggle(animates: false) { _ in Text("Kernel").padding() })
        XCTAssertTrue(presenter.isShown)
    }

    func testPrefersEnclosingVisibleToolbarItemViewAndHitTestsFullPillPadding() {
        let window = makeWindow()
        let itemView = NSView(frame: NSRect(x: 0, y: 0, width: 224, height: 36))
        let innerAnchor = NSView(frame: NSRect(x: 6, y: 10, width: 212, height: 16))
        itemView.addSubview(innerAnchor)

        let delegate = SingleItemToolbarDelegate(view: itemView)
        let toolbar = NSToolbar(identifier: "KernelPopoverPresenterTests.Toolbar")
        toolbar.delegate = delegate
        window.toolbar = toolbar
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let presenter = KernelPopoverPresenter()
        defer { presenter.close() }

        let offscreen = NSView(frame: .zero)
        presenter.registerAnchor(innerAnchor)
        presenter.registerAnchor(offscreen)

        guard case .view(let targetView, let parent, let hitTarget) = presenter.resolvePresentationTarget() else {
            return XCTFail("Expected .view presentation target for visible toolbar item")
        }
        XCTAssertTrue(parent === window)
        XCTAssertTrue(targetView === itemView)
        XCTAssertTrue(hitTarget === itemView)

        XCTAssertTrue(presenter.show(animates: false) { _ in Text("Kernel").padding() })
        XCTAssertTrue(presenter.isShown)

        // A click in the glass pill padding (inside itemView, outside innerAnchor) counts as the toggle target.
        let paddingPoint = itemView.convert(NSPoint(x: 2, y: 2), to: nil)
        XCTAssertTrue(presenter.isPointOnToggleTarget(paddingPoint, in: window))

        let outsidePoint = itemView.convert(NSPoint(x: -20, y: -20), to: nil)
        XCTAssertFalse(presenter.isPointOnToggleTarget(outsidePoint, in: window))
    }

    func testOverflowFallbackUsesRememberedToolbarItemWhenAnchorDetaches() {
        let window = makeWindow()
        let itemView = NSView(frame: NSRect(x: 0, y: 0, width: 224, height: 36))
        let innerAnchor = NSView(frame: NSRect(x: 6, y: 10, width: 212, height: 16))
        itemView.addSubview(innerAnchor)

        let delegate = SingleItemToolbarDelegate(view: itemView)
        let toolbar = NSToolbar(identifier: "KernelPopoverPresenterTests.Overflow")
        toolbar.delegate = delegate
        window.toolbar = toolbar
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let presenter = KernelPopoverPresenter()
        presenter.registerAnchor(innerAnchor)

        // Simulate toolbar overflow detaching the onscreen item view while keeping the item in toolbar.items.
        innerAnchor.removeFromSuperview()
        presenter.registerAnchor(innerAnchor)

        XCTAssertNil(presenter.resolvedAnchorView())
        guard case .toolbarItem(let item, let parent) = presenter.resolvePresentationTarget() else {
            return XCTFail("Expected .toolbarItem overflow fallback when anchor detaches")
        }
        XCTAssertTrue(item === delegate.item)
        XCTAssertTrue(parent === window)
    }

    func testStalePopoverDidCloseDoesNotTearDownNewlyShownPopover() {
        let window = makeWindow()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let liveAnchor = NSView(frame: NSRect(x: 40, y: 300, width: 184, height: 16))
        content.addSubview(liveAnchor)
        window.contentView = content
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let presenter = KernelPopoverPresenter()
        defer { presenter.close() }
        presenter.registerAnchor(liveAnchor)

        XCTAssertTrue(presenter.show(animates: false) { _ in Text("Kernel").padding() })
        XCTAssertTrue(presenter.isShown)

        // A delayed popoverDidClose from a different/prior NSPopover must not clear the active one.
        let stalePopover = NSPopover()
        presenter.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: stalePopover))
        XCTAssertTrue(presenter.isShown)

        // Closing the parent window triggers NSWindow.willCloseNotification and tears down the popover.
        window.close()
        XCTAssertFalse(presenter.isShown)
    }

    func testSwiftUIToolbarItemStaysResponsiveAcrossTitleAndLabelUpdates() {
        let state = KernelPopoverToolbarHarnessState()
        let presenter = KernelPopoverPresenter()
        defer { presenter.close() }

        let window = makeWindow()
        window.setContentSize(NSSize(width: 900, height: 500))
        window.contentView = NSHostingView(rootView: KernelPopoverToolbarHarnessView(state: state, presenter: presenter))
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        state.title = "Fremont Bridge"
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        state.chipText = "TypeScript · M5 Air · Running"
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertNotNil(presenter.resolvedAnchorView()?.window)
        XCTAssertTrue(presenter.toggle(animates: false) { _ in Text("Kernel").padding() })
        XCTAssertTrue(presenter.isShown)

        // Updating the chip while open must keep the popover visible.
        state.chipText = "TypeScript · M5 Air · Idle"
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(presenter.isShown)

        XCTAssertFalse(presenter.toggle(animates: false) { _ in Text("Kernel").padding() })
        XCTAssertFalse(presenter.isShown)
    }
}

@MainActor
@Observable
private final class KernelPopoverToolbarHarnessState {
    var title: String?
    var chipText = "TypeScript · M5 Air · Idle"
}

private struct KernelPopoverToolbarHarnessView: View {
    @State var state: KernelPopoverToolbarHarnessState
    let presenter: KernelPopoverPresenter

    var body: some View {
        NavigationSplitView {
            Text("Sidebar")
        } detail: {
            Text("Detail")
        }
        .toolbar {
            if let title = state.title {
                ToolbarItem(placement: .navigation) {
                    Text(title).font(.headline)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            ToolbarItem(placement: .navigation) {
                Button {} label: {
                    HStack(spacing: 5) {
                        Circle().fill(.blue).frame(width: 7, height: 7)
                        Text(state.chipText)
                        Image(systemName: "chevron.down")
                    }
                    .background(KernelPopoverAnchorReader { presenter.registerAnchor($0) })
                }
            }
        }
        .toolbar(removing: state.title != nil ? .title : nil)
    }
}
#endif
