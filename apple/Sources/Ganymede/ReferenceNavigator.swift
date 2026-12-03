import SwiftUI

/// The field above the API reference navigator's headings (#1160): filters the
/// bundled reference's pages and headings as you type.
struct ReferenceFilterField: View {
    @Binding var query: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(SidebarCaption())
                .accessibilityHidden(true)
            TextField("Filter reference", text: $query)
                .modifier(ReferenceFieldKeyboard())
                .accessibilityIdentifier("reference-filter-field")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SidebarCaption())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Reference Filter")
                .accessibilityIdentifier("reference-filter-clear")
            }
        }
    }
}

/// A heading's name is spelled exactly as the page spells it: no caps lock on
/// a phone's keyboard, no autocorrection of `display(obj)`.
private struct ReferenceFieldKeyboard: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        content
        #endif
    }
}

/// A reference page's headings (#1160), as rows of a sidebar's list: the page
/// itself, then each heading, a subsection indented under its section. Both
/// the Mac's navigator and the iPad's and iPhone's list draw these, so a
/// heading opens the same way wherever it is listed.
struct ReferenceNavigatorRows: View {
    let pages: [ReferenceIndex.Page]
    let open: (ReferenceIndex.Page, ReferenceIndex.Entry?) -> Void

    var body: some View {
        ForEach(pages) { page in
            Button {
                open(page, nil)
            } label: {
                Label {
                    Text(page.title)
                        .fontWeight(.semibold)
                        .lineLimit(2)
                } icon: {
                    Image(systemName: "book")
                }
                .foregroundStyle(SidebarInk())
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reference-page-\(page.id)")

            ForEach(page.entries) { entry in
                Button {
                    open(page, entry)
                } label: {
                    Text(entry.title)
                        .font(.callout)
                        .lineLimit(2)
                        .foregroundStyle(entry.isSubsection ? AnyShapeStyle(SidebarCaption()) : AnyShapeStyle(SidebarInk()))
                        .padding(.leading, entry.isSubsection ? 14 : 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("reference-anchor-\(entry.anchor)")
            }
        }
    }
}

/// The reference's pages and headings for an empty search.
func referenceEmptyMessage(index: ReferenceIndex?, query: String) -> String? {
    guard let index else {
        return "This build has no reference contents."
    }
    guard index.filtered(query).isEmpty else { return nil }
    return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? "The reference lists no headings."
        : "No headings match “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”."
}

#if os(macOS)
/// The Mac sidebar's API Reference tab (#1160): every page of the bundled
/// reference with its headings, filtered as you type. A heading opens Help ›
/// API Reference at that heading, in the window it already has or a new one.
struct ReferenceNavigator: View {
    @Environment(\.openWindow) private var openWindow
    @SceneStorage("navigator.reference.query") private var query = ""

    private var index: ReferenceIndex? { APIReferenceNavigator.shared.index }

    var body: some View {
        VStack(spacing: 0) {
            ReferenceFilterField(query: $query)
                .padding(.horizontal, 10)
                .padding(.top, 8)
            if let message = referenceEmptyMessage(index: index, query: query) {
                Spacer(minLength: 0)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(SidebarCaption())
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("reference-empty")
                Spacer(minLength: 0)
            } else if let index {
                List {
                    ReferenceNavigatorRows(pages: index.filtered(query), open: open)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
        .accessibilityIdentifier("reference-navigator")
    }

    private func open(_ page: ReferenceIndex.Page, _ entry: ReferenceIndex.Entry?) {
        APIReferenceNavigator.shared.open(page: page, anchor: entry)
        NSApp.activate()
        openWindow(id: APIReferenceResources.windowID)
    }
}
#endif
