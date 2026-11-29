#if os(iOS)
import SwiftUI
import UIKit

/// The iPad's right inspector (#276): the notebook's Outline and its kernel's
/// Variables, picked with a segmented control. Shown as a resizable trailing
/// column in wide landscape (or full-screen when filling), and via
/// `IPadInspectorSheet` in portrait or narrow Split View (`< 600pt`).
struct IPadInspector: View {
    @Bindable var inspector: InspectorController
    var page: PageModel
    /// The width of the area the notebook and inspector share, for clamping
    /// the column width.
    let available: Double
    /// It fills the screen (#276): as wide as the area, not resizable.
    var fills = false
    /// Toggles fill-the-screen for the inspector.
    var toggleFill: () -> Void = {}
    /// Hides the inspector.
    var onDismiss: () -> Void = {}
    /// The width when a drag of the leading resize edge began.
    @State private var dragStart: Double?

    var body: some View {
        HStack(spacing: 0) {
            if !fills { resizeEdge }
            IPadInspectorContent(
                inspector: inspector,
                page: page,
                fills: fills,
                leadingPadding: fills ? 12 : 4,
                onPickOutline: {
                    if fills { toggleFill() }
                },
                toggleFill: toggleFill,
                onDismiss: onDismiss
            )
        }
        .frame(
            width: fills
                ? nil
                : CGFloat(min(
                    inspector.width,
                    max(InspectorController.minWidth, available - InspectorController.notebookRoom)
                ))
        )
        .frame(maxWidth: fills ? .infinity : nil, maxHeight: .infinity)
        .background(Color(uiColor: .secondarySystemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ipad-inspector-panel")
    }

    /// Leading divider and drag handle to resize the trailing column.
    private var resizeEdge: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(width: 1)
            Spacer(minLength: 0)
        }
        .frame(width: 8)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? inspector.width
                    dragStart = start
                    inspector.resize(to: start - drag.translation.width, available: available)
                }
                .onEnded { _ in dragStart = nil }
        )
        .accessibilityLabel("Resize the inspector")
        .accessibilityIdentifier("ipad-inspector-resize-edge")
    }
}

/// Sheet presentation of the iPad inspector for portrait or narrow Split View
/// (`< 600pt`, #276): `.medium` and `.large` detents with a visible drag
/// indicator; tapping an Outline heading jumps to the cell and dismisses the
/// sheet.
struct IPadInspectorSheet: View {
    @Bindable var inspector: InspectorController
    var page: PageModel
    /// Fills the screen with the inspector (leaves the sheet).
    var toggleFill: () -> Void = {}
    /// Dismisses the inspector.
    var onDismiss: () -> Void = {}

    var body: some View {
        IPadInspectorContent(
            inspector: inspector,
            page: page,
            fills: false,
            leadingPadding: 12,
            onPickOutline: onDismiss,
            toggleFill: toggleFill,
            onDismiss: onDismiss
        )
        .background(Color(uiColor: .secondarySystemBackground).ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ipad-inspector-panel")
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Shared header (segmented Outline/Variables picker, Fill Screen/Restore,
/// Close) and tab content for both the iPad trailing column and sheet.
private struct IPadInspectorContent: View {
    @Bindable var inspector: InspectorController
    var page: PageModel
    let fills: Bool
    let leadingPadding: CGFloat
    let onPickOutline: () -> Void
    let toggleFill: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch inspector.tab {
            case .outline:
                List {
                    IPadOutlineRows(page: page, picked: onPickOutline)
                }
                .listStyle(.plain)
                .accessibilityIdentifier("ipad-inspector-outline")
            case .variables:
                VariablesInspector(page: page)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Picker("Inspector", selection: $inspector.tab) {
                ForEach(InspectorTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("ipad-inspector-tab-picker")

            Button(action: toggleFill) {
                Image(
                    systemName: fills
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right"
                )
                .frame(minWidth: 36, minHeight: IPadLayout.minimumTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(fills ? "Restore Layout" : "Fill Screen")
            .accessibilityIdentifier("ipad-inspector-fill-button")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 36, minHeight: IPadLayout.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide Inspector")
            .accessibilityIdentifier("ipad-inspector-close-button")
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
    }
}
#endif
