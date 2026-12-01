import Foundation
import SwiftUI

/// Column alignment in a GFM pipe table (`:---`, `:---:`, `---:`).
enum AgentMarkdownAlignment: Equatable, Sendable {
    case leading
    case center
    case trailing

    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

/// One item in a Markdown bullet, ordered, or task list.
struct AgentMarkdownListItem: Equatable, Sendable {
    let orderedNumber: Int?
    let taskChecked: Bool?
    let indent: Int
    let text: String
}

/// Block-level AST produced by `AgentMarkdownParser` for assistant replies in
/// `AgentInspectorView` (#1117).
enum AgentMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case codeBlock(language: String?, code: String)
    case table(headers: [String], alignments: [AgentMarkdownAlignment], rows: [[String]])
    case list([AgentMarkdownListItem])
    case blockquote([AgentMarkdownBlock])
    case thematicBreak
}

/// Pure-Swift block-level GFM Markdown parser (headings, fenced code blocks,
/// GFM pipe tables with column alignment, bullet/ordered/task lists,
/// blockquotes, thematic breaks, and paragraphs). Tolerates incomplete
/// streaming blocks (such as unclosed code fences) without failing.
enum AgentMarkdownParser {
    private static let maxBlockquoteDepth = 8
    private static let maxListIndentLevel = 4

    static func parse(_ markdown: String) -> [AgentMarkdownBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        return parse(lines: lines, depth: 0)
    }

    private static func parse(lines: [String], depth: Int) -> [AgentMarkdownBlock] {
        var blocks: [AgentMarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                i += 1
                continue
            }

            if let fence = parseFenceOpen(line) {
                var codeLines: [String] = []
                var j = i + 1
                while j < lines.count {
                    if isFenceClose(lines[j], char: fence.char, minLength: fence.length) {
                        j += 1
                        break
                    }
                    codeLines.append(lines[j])
                    j += 1
                }
                blocks.append(.codeBlock(language: fence.language, code: codeLines.joined(separator: "\n")))
                i = j
                continue
            }

            if let heading = parseATXHeading(line) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            if isThematicBreak(line) {
                blocks.append(.thematicBreak)
                i += 1
                continue
            }

            if depth < maxBlockquoteDepth, isBlockquoteLine(line) {
                var quoteLines: [String] = []
                var j = i
                while j < lines.count, isBlockquoteLine(lines[j]) {
                    quoteLines.append(stripBlockquotePrefix(lines[j]))
                    j += 1
                }
                let inner = parse(lines: quoteLines, depth: depth + 1)
                if !inner.isEmpty {
                    blocks.append(.blockquote(inner))
                }
                i = j
                continue
            }

            if let (tableBlock, nextIndex) = parseTable(lines: lines, start: i) {
                blocks.append(tableBlock)
                i = nextIndex
                continue
            }

            if parseListItem(line) != nil {
                let (items, nextIndex) = parseList(lines: lines, start: i)
                blocks.append(.list(items))
                i = nextIndex
                continue
            }

            // Paragraph: gather consecutive lines until blank line or next block construct.
            var paraLines: [String] = [line.trimmingCharacters(in: .whitespaces)]
            var j = i + 1
            while j < lines.count {
                let next = lines[j]
                if next.trimmingCharacters(in: .whitespaces).isEmpty
                    || parseFenceOpen(next) != nil
                    || parseATXHeading(next) != nil
                    || isThematicBreak(next)
                    || (depth < maxBlockquoteDepth && isBlockquoteLine(next))
                    || parseListItem(next) != nil
                    || parseTable(lines: lines, start: j) != nil
                {
                    break
                }
                paraLines.append(next.trimmingCharacters(in: .whitespaces))
                j += 1
            }
            blocks.append(.paragraph(paraLines.joined(separator: "\n")))
            i = j
        }

        return blocks
    }

    // MARK: - Block helpers

    private static func leadingSpacesCount(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    private struct FenceOpen {
        let char: Character
        let length: Int
        let language: String?
    }

    private static func parseFenceOpen(_ line: String) -> FenceOpen? {
        let spaces = leadingSpacesCount(line)
        guard spaces <= 3 else { return nil }
        let rest = line.dropFirst(spaces)
        guard let mark = rest.first, mark == "`" || mark == "~" else { return nil }
        let run = rest.prefix(while: { $0 == mark }).count
        guard run >= 3 else { return nil }
        let info = rest.dropFirst(run)
        // CommonMark: backtick fence info strings cannot contain backticks.
        if mark == "`", info.contains("`") { return nil }
        let trimmedInfo = info.trimmingCharacters(in: .whitespaces)
        let lang = trimmedInfo.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
        return FenceOpen(char: mark, length: run, language: lang)
    }

    private static func isFenceClose(_ line: String, char: Character, minLength: Int) -> Bool {
        let spaces = leadingSpacesCount(line)
        guard spaces <= 3 else { return false }
        let rest = line.dropFirst(spaces)
        let run = rest.prefix(while: { $0 == char }).count
        guard run >= minLength else { return false }
        return rest.dropFirst(run).allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func parseATXHeading(_ line: String) -> (level: Int, text: String)? {
        let spaces = leadingSpacesCount(line)
        guard spaces <= 3 else { return nil }
        let rest = line.dropFirst(spaces)
        let hashes = rest.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let afterHashes = rest.dropFirst(hashes)
        if let first = afterHashes.first, first != " " && first != "\t" {
            return nil
        }
        var content = afterHashes.trimmingCharacters(in: .whitespaces)
        if content.hasSuffix("#") {
            var withoutTrailing = content[...]
            while withoutTrailing.last == "#" {
                withoutTrailing = withoutTrailing.dropLast()
            }
            if withoutTrailing.isEmpty {
                content = ""
            } else if let lastBefore = withoutTrailing.last, lastBefore == " " || lastBefore == "\t" {
                content = String(withoutTrailing).trimmingCharacters(in: .whitespaces)
            }
        }
        return (hashes, content)
    }

    private static func isThematicBreak(_ line: String) -> Bool {
        let spaces = leadingSpacesCount(line)
        guard spaces <= 3 else { return false }
        let stripped = line.dropFirst(spaces).filter { $0 != " " && $0 != "\t" }
        guard stripped.count >= 3, let mark = stripped.first else { return false }
        guard mark == "-" || mark == "*" || mark == "_" else { return false }
        return stripped.allSatisfy { $0 == mark }
    }

    private static func isBlockquoteLine(_ line: String) -> Bool {
        let spaces = leadingSpacesCount(line)
        guard spaces <= 3 else { return false }
        return line.dropFirst(spaces).first == ">"
    }

    private static func stripBlockquotePrefix(_ line: String) -> String {
        let spaces = leadingSpacesCount(line)
        var rest = line.dropFirst(min(spaces, 3))
        if rest.first == ">" {
            rest = rest.dropFirst()
            if rest.first == " " {
                rest = rest.dropFirst()
            }
        }
        return String(rest)
    }

    // MARK: - GFM tables

    static func parseTableDelimiterRow(_ line: String) -> [AgentMarkdownAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.contains("-") else { return nil }
        var inner = trimmed
        if inner.hasPrefix("|") { inner.removeFirst() }
        if inner.hasSuffix("|") { inner.removeLast() }
        let parts = inner.split(separator: "|", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }

        var alignments: [AgentMarkdownAlignment] = []
        alignments.reserveCapacity(parts.count)
        for part in parts {
            let cell = part.trimmingCharacters(in: .whitespaces)
            guard !cell.isEmpty else { return nil }
            let leftColon = cell.hasPrefix(":")
            let rightColon = cell.hasSuffix(":")
            var dashes = cell[...]
            if leftColon { dashes = dashes.dropFirst() }
            if rightColon, !dashes.isEmpty { dashes = dashes.dropLast() }
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            if leftColon && rightColon {
                alignments.append(.center)
            } else if rightColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    static func splitTableRow(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        let chars = Array(trimmed)
        let count = chars.count
        var rawCells: [String] = []
        var current = ""
        var idx = 0
        var inCodeSpanLength = 0
        var startsWithPipe = false
        var endsWithUnescapedPipe = false

        while idx < count {
            let ch = chars[idx]

            if ch == "`" {
                var runEnd = idx
                while runEnd < count && chars[runEnd] == "`" { runEnd += 1 }
                let runLen = runEnd - idx
                if inCodeSpanLength == 0 {
                    if hasMatchingBacktickRun(in: chars, from: runEnd, length: runLen) {
                        inCodeSpanLength = runLen
                    }
                } else if runLen == inCodeSpanLength {
                    inCodeSpanLength = 0
                }
                current.append(contentsOf: chars[idx..<runEnd])
                idx = runEnd
                continue
            }

            if ch == "\\", idx + 1 < count, chars[idx + 1] == "|" {
                current.append("|")
                idx += 2
                continue
            }

            if ch == "|", inCodeSpanLength == 0 {
                if idx == 0 { startsWithPipe = true }
                if idx == count - 1 { endsWithUnescapedPipe = true }
                rawCells.append(current)
                current = ""
                idx += 1
                continue
            }

            current.append(ch)
            idx += 1
        }
        rawCells.append(current)

        if startsWithPipe, !rawCells.isEmpty {
            rawCells.removeFirst()
        }
        if endsWithUnescapedPipe, !rawCells.isEmpty {
            rawCells.removeLast()
        }
        return rawCells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func hasMatchingBacktickRun(
        in chars: [Character],
        from start: Int,
        length: Int
    ) -> Bool {
        var i = start
        while i < chars.count {
            if chars[i] == "`" {
                var end = i
                while end < chars.count && chars[end] == "`" { end += 1 }
                if end - i == length { return true }
                i = end
            } else {
                i += 1
            }
        }
        return false
    }

    private static func parseTable(
        lines: [String],
        start: Int
    ) -> (AgentMarkdownBlock, Int)? {
        guard start + 1 < lines.count else { return nil }
        let headerLine = lines[start]
        let delimiterLine = lines[start + 1]
        guard headerLine.contains("|") || delimiterLine.contains("|") else { return nil }
        guard let alignments = parseTableDelimiterRow(delimiterLine) else { return nil }
        let headers = splitTableRow(headerLine)
        guard !headers.isEmpty, headers.count == alignments.count else { return nil }

        let colCount = headers.count
        var rows: [[String]] = []
        var j = start + 2
        while j < lines.count {
            let rowLine = lines[j]
            if rowLine.trimmingCharacters(in: .whitespaces).isEmpty
                || !rowLine.contains("|")
                || parseFenceOpen(rowLine) != nil
                || parseATXHeading(rowLine) != nil
                || isThematicBreak(rowLine)
                || isBlockquoteLine(rowLine)
                || parseListItem(rowLine) != nil
            {
                break
            }
            var cells = splitTableRow(rowLine)
            if cells.count < colCount {
                cells.append(contentsOf: Array(repeating: "", count: colCount - cells.count))
            } else if cells.count > colCount {
                cells = Array(cells.prefix(colCount))
            }
            rows.append(cells)
            j += 1
        }

        return (.table(headers: headers, alignments: alignments, rows: rows), j)
    }

    // MARK: - Lists

    private struct ParsedListLine {
        let indentSpaces: Int
        let orderedNumber: Int?
        let taskChecked: Bool?
        let text: String
    }

    private static func parseListItem(_ line: String) -> ParsedListLine? {
        var spaces = 0
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " {
                spaces += 1
                idx = line.index(after: idx)
            } else if ch == "\t" {
                spaces += 2
                idx = line.index(after: idx)
            } else {
                break
            }
        }
        guard idx < line.endIndex else { return nil }

        let rest = line[idx...]

        if let first = rest.first, first == "-" || first == "*" || first == "+" {
            let afterMark = rest.index(after: rest.startIndex)
            guard afterMark < rest.endIndex, rest[afterMark] == " " || rest[afterMark] == "\t" else {
                return nil
            }
            let contentStart = rest.index(after: afterMark)
            let rawText = String(rest[contentStart...]).trimmingCharacters(in: .whitespaces)
            let (taskChecked, text) = extractTaskPrefix(rawText)
            return ParsedListLine(
                indentSpaces: spaces,
                orderedNumber: nil,
                taskChecked: taskChecked,
                text: text
            )
        }

        var numEnd = rest.startIndex
        var digitCount = 0
        while numEnd < rest.endIndex, rest[numEnd].isASCII, rest[numEnd].isNumber, digitCount < 9 {
            numEnd = rest.index(after: numEnd)
            digitCount += 1
        }
        if digitCount > 0, numEnd < rest.endIndex, rest[numEnd] == "." || rest[numEnd] == ")" {
            let afterDelim = rest.index(after: numEnd)
            guard afterDelim < rest.endIndex, rest[afterDelim] == " " || rest[afterDelim] == "\t" else {
                return nil
            }
            let number = Int(rest[rest.startIndex..<numEnd]) ?? 1
            let contentStart = rest.index(after: afterDelim)
            let text = String(rest[contentStart...]).trimmingCharacters(in: .whitespaces)
            return ParsedListLine(
                indentSpaces: spaces,
                orderedNumber: number,
                taskChecked: nil,
                text: text
            )
        }

        return nil
    }

    private static func extractTaskPrefix(_ text: String) -> (Bool?, String) {
        if text == "[ ]" { return (false, "") }
        if text == "[x]" || text == "[X]" { return (true, "") }
        if text.hasPrefix("[ ] ") || text.hasPrefix("[ ]\t") {
            return (false, String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces))
        }
        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") || text.hasPrefix("[x]\t") || text.hasPrefix("[X]\t") {
            return (true, String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces))
        }
        return (nil, text)
    }

    private static func parseList(
        lines: [String],
        start: Int
    ) -> ([AgentMarkdownListItem], Int) {
        var items: [AgentMarkdownListItem] = []
        var indentStack: [Int] = []
        var j = start

        while j < lines.count {
            let line = lines[j]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                // Allow a single blank line between loose list items.
                if j + 1 < lines.count, parseListItem(lines[j + 1]) != nil {
                    j += 1
                    continue
                }
                break
            }

            if isThematicBreak(line) {
                break
            }

            if let parsed = parseListItem(line) {
                while let top = indentStack.last, parsed.indentSpaces < top {
                    indentStack.removeLast()
                }
                if indentStack.isEmpty || parsed.indentSpaces > indentStack.last! {
                    indentStack.append(parsed.indentSpaces)
                }
                let level = min(max(0, indentStack.count - 1), maxListIndentLevel)
                items.append(
                    AgentMarkdownListItem(
                        orderedNumber: parsed.orderedNumber,
                        taskChecked: parsed.taskChecked,
                        indent: level,
                        text: parsed.text
                    )
                )
                j += 1
                continue
            }

            // Indented continuation line belonging to the current list item.
            if !items.isEmpty,
               leadingSpacesCount(line) >= 2,
               parseFenceOpen(line) == nil,
               parseATXHeading(line) == nil,
               !isBlockquoteLine(line),
               parseTable(lines: lines, start: j) == nil
            {
                let last = items.removeLast()
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let joined = last.text.isEmpty ? trimmed : "\(last.text)\n\(trimmed)"
                items.append(
                    AgentMarkdownListItem(
                        orderedNumber: last.orderedNumber,
                        taskChecked: last.taskChecked,
                        indent: last.indent,
                        text: joined
                    )
                )
                j += 1
                continue
            }

            break
        }

        return (items, j)
    }
}

/// Inline Markdown conversion and link sanitization for SwiftUI `Text`.
enum AgentMarkdownInline {
    /// Only allows external `http`, `https`, and `mailto` URLs inside assistant replies.
    static func isSafeLinkURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https" || scheme == "mailto"
    }

    /// Normalizes `<br>` / `<br/>` tags outside inline code spans (common inside GFM table cells) to newlines.
    static func normalizeLineBreaks(_ markdown: String) -> String {
        guard markdown.contains("<") else { return markdown }
        let chars = Array(markdown)
        let count = chars.count
        var result = ""
        result.reserveCapacity(count)
        var idx = 0
        var inCodeSpanLength = 0

        while idx < count {
            if chars[idx] == "`" {
                var runEnd = idx
                while runEnd < count && chars[runEnd] == "`" { runEnd += 1 }
                let runLen = runEnd - idx
                if inCodeSpanLength == 0 {
                    if AgentMarkdownParser.hasMatchingBacktickRun(in: chars, from: runEnd, length: runLen) {
                        inCodeSpanLength = runLen
                    }
                } else if runLen == inCodeSpanLength {
                    inCodeSpanLength = 0
                }
                result.append(contentsOf: chars[idx..<runEnd])
                idx = runEnd
                continue
            }

            if inCodeSpanLength == 0, chars[idx] == "<", let brEnd = matchBrTagEnd(in: chars, from: idx) {
                result.append("\n")
                idx = brEnd
                continue
            }

            result.append(chars[idx])
            idx += 1
        }
        return result
    }

    private static func matchBrTagEnd(in chars: [Character], from start: Int) -> Int? {
        let count = chars.count
        var i = start + 1
        while i < count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        guard i + 1 < count,
              (chars[i] == "b" || chars[i] == "B"),
              (chars[i + 1] == "r" || chars[i + 1] == "R")
        else { return nil }
        i += 2
        while i < count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        if i < count && chars[i] == "/" {
            i += 1
            while i < count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
        }
        guard i < count && chars[i] == ">" else { return nil }
        return i + 1
    }

    /// Parses inline Markdown into a styled, link-sanitized `AttributedString`.
    static func attributedString(
        from markdown: String,
        codeFont: Font = .system(.callout, design: .monospaced),
        codeBackground: Color = Color.primary.opacity(0.08),
        linkColor: Color = .accentColor
    ) -> AttributedString {
        let prepared = normalizeLineBreaks(markdown)
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        var attributed = (try? AttributedString(markdown: prepared, options: options))
            ?? AttributedString(prepared)

        let unsafeLinkRanges = attributed.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let url = run.link, !isSafeLinkURL(url) else { return nil }
            return run.range
        }
        for range in unsafeLinkRanges {
            attributed[range].link = nil
        }

        let safeLinkRanges = attributed.runs.compactMap { run -> Range<AttributedString.Index>? in
            run.link != nil ? run.range : nil
        }
        for range in safeLinkRanges {
            attributed[range].foregroundColor = linkColor
        }

        let codeRuns: [(Range<AttributedString.Index>, Bool)] = attributed.runs.compactMap { run in
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else {
                return nil
            }
            return (run.range, intent.contains(.stronglyEmphasized))
        }
        for (range, isBold) in codeRuns {
            attributed[range].font = isBold ? codeFont.bold() : codeFont
            attributed[range].backgroundColor = codeBackground
        }

        return attributed
    }
}

/// Native SwiftUI Markdown renderer for assistant turns in `AgentInspectorView`.
struct AgentMarkdownView: View {
    let markdown: String

    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let blocks = AgentMarkdownParser.parse(markdown)
        let linkColor = appTheme.color(.accentText, for: colorScheme)
        let codeBackground = Color.primary.opacity(0.08)

        AgentMarkdownBlocksView(
            blocks: blocks,
            codeBackground: codeBackground,
            linkColor: linkColor
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

private struct AgentMarkdownBlocksView: View {
    let blocks: [AgentMarkdownBlock]
    let codeBackground: Color
    let linkColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: AgentMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            let style = headingStyle(for: level)
            AgentMarkdownText(
                text,
                font: style.font,
                codeFont: style.codeFont,
                codeBackground: codeBackground,
                linkColor: linkColor
            )
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .paragraph(let text):
            AgentMarkdownText(
                text,
                font: .callout,
                codeFont: .system(.callout, design: .monospaced),
                codeBackground: codeBackground,
                linkColor: linkColor
            )
            .frame(maxWidth: .infinity, alignment: .leading)

        case .codeBlock(let language, let code):
            AgentMarkdownCodeBlockView(language: language, code: code)

        case .table(let headers, let alignments, let rows):
            AgentMarkdownTableView(
                headers: headers,
                alignments: alignments,
                rows: rows,
                codeBackground: codeBackground,
                linkColor: linkColor
            )

        case .list(let items):
            AgentMarkdownListView(
                items: items,
                codeBackground: codeBackground,
                linkColor: linkColor
            )

        case .blockquote(let inner):
            AnyView(
                AgentMarkdownBlocksView(
                    blocks: inner,
                    codeBackground: codeBackground,
                    linkColor: linkColor
                )
            )
            .foregroundStyle(.secondary)
            .padding(.leading, 10)
            .padding(.vertical, 2)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.primary.opacity(0.22))
                    .frame(width: 2.5)
            }

        case .thematicBreak:
            Divider()
                .padding(.vertical, 2)
        }
    }

    private func headingStyle(for level: Int) -> (font: Font, codeFont: Font) {
        switch level {
        case 1:
            return (.headline.weight(.bold), .system(.headline, design: .monospaced).weight(.bold))
        case 2:
            return (.callout.weight(.bold), .system(.callout, design: .monospaced).weight(.bold))
        case 3:
            return (.callout.weight(.semibold), .system(.callout, design: .monospaced).weight(.semibold))
        default:
            return (.subheadline.weight(.semibold), .system(.subheadline, design: .monospaced).weight(.semibold))
        }
    }
}

private struct AgentMarkdownText: View {
    let text: String
    let font: Font
    let codeFont: Font
    let codeBackground: Color
    let linkColor: Color

    init(
        _ text: String,
        font: Font,
        codeFont: Font,
        codeBackground: Color,
        linkColor: Color
    ) {
        self.text = text
        self.font = font
        self.codeFont = codeFont
        self.codeBackground = codeBackground
        self.linkColor = linkColor
    }

    var body: some View {
        Text(
            AgentMarkdownInline.attributedString(
                from: text,
                codeFont: codeFont,
                codeBackground: codeBackground,
                linkColor: linkColor
            )
        )
        .font(font)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AgentMarkdownCodeBlockView: View {
    let language: String?
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let language, !language.isEmpty {
                Text(language)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                Divider()
            }
            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
    }
}

private struct AgentMarkdownListView: View {
    let items: [AgentMarkdownListItem]
    let codeBackground: Color
    let linkColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    marker(for: item)
                    AgentMarkdownText(
                        item.text,
                        font: .callout,
                        codeFont: .system(.callout, design: .monospaced),
                        codeBackground: codeBackground,
                        linkColor: linkColor
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, CGFloat(item.indent) * 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func marker(for item: AgentMarkdownListItem) -> some View {
        if let checked = item.taskChecked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.caption)
                .foregroundStyle(checked ? linkColor : Color.secondary)
                .accessibilityLabel(checked ? "Completed task" : "Incomplete task")
        } else if let number = item.orderedNumber {
            Text("\(number).")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        } else {
            Text(bulletSymbol(for: item.indent))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func bulletSymbol(for indent: Int) -> String {
        switch indent % 3 {
        case 0: return "•"
        case 1: return "◦"
        default: return "▪"
        }
    }
}

private struct AgentMarkdownTableView: View {
    let headers: [String]
    let alignments: [AgentMarkdownAlignment]
    let rows: [[String]]
    let codeBackground: Color
    let linkColor: Color

    @State private var containerWidth: CGFloat = 0

    private var columnCount: Int { headers.count }

    /// Keeps 2–3 column tables wrapping comfortably within the inspector width,
    /// while wider tables scroll horizontally rather than crushing columns.
    private var targetTableWidth: CGFloat? {
        guard containerWidth > 0 else { return nil }
        let minPerColumn: CGFloat = columnCount <= 3 ? 64 : 88
        let minWidth = CGFloat(columnCount) * minPerColumn
        return max(containerWidth, minWidth)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { col, header in
                        let align = alignment(for: col)
                        AgentMarkdownText(
                            header,
                            font: .caption.weight(.semibold),
                            codeFont: .system(.caption, design: .monospaced).weight(.semibold),
                            codeBackground: codeBackground,
                            linkColor: linkColor
                        )
                        .multilineTextAlignment(align.textAlignment)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .gridColumnAlignment(align.horizontalAlignment)
                    }
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.18))
                    .frame(height: 1)

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    if rowIndex > 0 {
                        Divider()
                            .gridCellUnsizedAxes(.horizontal)
                    }
                    GridRow {
                        ForEach(0..<columnCount, id: \.self) { col in
                            let align = alignment(for: col)
                            let cell = col < row.count ? row[col] : ""
                            AgentMarkdownText(
                                cell,
                                font: .caption,
                                codeFont: .system(.caption, design: .monospaced),
                                codeBackground: codeBackground,
                                linkColor: linkColor
                            )
                            .multilineTextAlignment(align.textAlignment)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .gridColumnAlignment(align.horizontalAlignment)
                        }
                    }
                }
            }
            .frame(width: targetTableWidth, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.primary.opacity(0.14), lineWidth: 0.5)
        )
        .onGeometryChange(
            for: CGFloat.self,
            of: { $0.size.width },
            action: { newWidth in
                if abs(containerWidth - newWidth) > 0.5 {
                    containerWidth = newWidth
                }
            }
        )
    }

    private func alignment(for col: Int) -> AgentMarkdownAlignment {
        col < alignments.count ? alignments[col] : .leading
    }
}
