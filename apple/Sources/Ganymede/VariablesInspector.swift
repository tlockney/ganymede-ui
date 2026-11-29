import SwiftUI

/// The kernel's variables (#242, #249, #276), as the page reads them for the
/// inspector: name, type and a short value, objects expanding a level at
/// a time. Shared between the Mac and iPad inspectors.
struct VariablesInspector: View {
    var page: PageModel

    var body: some View {
        let variables = page.state.variables
        Group {
            if !page.state.hasNotebook {
                note("No notebook open")
            } else if let variables, variables.state == "ready", !variables.rows.isEmpty {
                rowsList(variables.rows)
            } else {
                note(Self.message(for: variables))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("variables-inspector")
    }

    @ViewBuilder
    private func rowsList(_ rows: [PageState.Variables.Row]) -> some View {
        let list = List(rows) { row in
            VariableRow(row: row) {
                page.run("toggle-variable", arg: PageState.variablePath(row))
            }
        }
        #if os(macOS)
        list.listStyle(.inset)
        #else
        list.listStyle(.plain)
        #endif
    }

    /// What shows instead of rows, as the page's own view words it.
    static func message(for variables: PageState.Variables?) -> String {
        switch variables?.state {
        case "no-kernel": "Run a cell to see its variables."
        case "unsupported": "This kernel can’t list variables."
        case "error": "Couldn’t read the variables: \(variables?.message ?? "")"
        case "ready": "No variables yet."
        default: "Reading variables…"
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
    }
}

private struct VariableRow: View {
    let row: PageState.Variables.Row
    let toggle: () -> Void

    var body: some View {
        #if os(macOS)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Group {
                if row.expandable {
                    Button(action: toggle) {
                        Image(systemName: row.expanded ? "chevron.down" : "chevron.right")
                            .font(.caption)
                            .frame(width: 12)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(row.expanded ? "Collapse" : "Expand") \(row.name)")
                } else {
                    Color.clear.frame(width: 12, height: 1)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 12)
            details
        }
        .help("\(row.name): \(row.type) = \(row.value)")
        #else
        HStack(alignment: .center, spacing: 6) {
            Group {
                if row.expandable {
                    Button(action: toggle) {
                        Image(systemName: row.expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 32, minHeight: IPadLayout.minimumTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(row.expanded ? "Collapse" : "Expand") \(row.name)")
                } else {
                    Color.clear.frame(width: 24, height: 1)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 16)
            details
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: IPadLayout.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if row.expandable { toggle() }
                }
        }
        #endif
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(row.type)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(row.value)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)
        }
    }
}
