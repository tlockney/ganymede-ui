import SwiftUI
import XCTest

/// The agent code fence's highlighting (#1139): the language a fence names,
/// the colors its captures get, and the UTF-16 to character offsets that let
/// `AttributedString` color it.
final class AgentCodeHighlightTests: XCTestCase {
    func testFenceNamesMapToEditorLanguages() {
        // Every row of the brief's table, plus the brace and dot spellings.
        for name in ["ts", "typescript", "mts", "cts", "TS", "{.ts}", ".ts"] {
            XCTAssertEqual(TextLanguage(fenceInfo: name), .typescript, name)
        }
        XCTAssertEqual(TextLanguage(fenceInfo: "{.tsx}"), .tsx)
        for name in ["js", "javascript", "mjs", "cjs", "jsx", "node"] {
            XCTAssertEqual(TextLanguage(fenceInfo: name), .javascript, name)
        }
        for name in ["py", "python", "python3"] {
            XCTAssertEqual(TextLanguage(fenceInfo: name), .python, name)
        }
        for name in ["sh", "bash", "zsh", "shell"] {
            XCTAssertEqual(TextLanguage(fenceInfo: name), .bash, name)
        }
        XCTAssertEqual(TextLanguage(fenceInfo: "jsonc"), .json)
        XCTAssertEqual(TextLanguage(fenceInfo: "yml"), .yaml)
        XCTAssertEqual(TextLanguage(fenceInfo: "toml"), .toml)
        XCTAssertEqual(TextLanguage(fenceInfo: "md"), .markdown)
        XCTAssertEqual(TextLanguage(fenceInfo: "ts title=\"a.ts\""), .typescript)

        // Plain text, unknown names and an empty fence stay unhighlighted.
        for name in ["text", "plain", "plaintext", "console", "output", "", "nope", "pyi"] {
            XCTAssertNil(TextLanguage(fenceInfo: name), name)
        }
    }

    func testCapturesUseTheJupyterLabColors() {
        let number = SidebarRGB(red: 1, green: 2, blue: 3)
        let palette = NotebookSyntaxPalette.light(editorNumber: number)

        XCTAssertEqual(palette.rgb(forCapture: "keyword.return", text: "return"), palette.keyword)
        XCTAssertEqual(palette.rgb(forCapture: "keyword", text: "const"), palette.keyword)
        // CodeMirror tags booleans `t.bool`, which jupyterHighlightStyle colors
        // as a keyword; numbers take the theme's editor-number token.
        XCTAssertEqual(palette.rgb(forCapture: "boolean", text: "true"), palette.keyword)
        XCTAssertEqual(palette.rgb(forCapture: "atom", text: "self"), palette.atom)
        XCTAssertEqual(palette.rgb(forCapture: "number", text: "42"), number)
        XCTAssertEqual(palette.rgb(forCapture: "float", text: "1.5"), number)
        XCTAssertEqual(palette.rgb(forCapture: "variable", text: "x"), palette.variable)
        // Lezer has no tag for builtins like `console`; `this`/`self` are `t.self`.
        XCTAssertNil(palette.rgb(forCapture: "variable.builtin", text: "console"))
        XCTAssertEqual(palette.rgb(forCapture: "variable.self", text: "self"), palette.variable2)
        // Only definitions take the definition color: a plain call is
        // uncolored in a cell, a member call takes the property color.
        XCTAssertNil(palette.rgb(forCapture: "function.call", text: "solve"))
        XCTAssertNil(palette.rgb(forCapture: "function.builtin", text: "print"))
        XCTAssertEqual(palette.rgb(forCapture: "method.call", text: "log"), palette.property)
        XCTAssertEqual(palette.rgb(forCapture: "variable.parameter", text: "x"), palette.variable2)
        XCTAssertEqual(palette.rgb(forCapture: "property", text: "name"), palette.property)
        XCTAssertEqual(palette.rgb(forCapture: "string.special", text: "`"), palette.string2)
        XCTAssertEqual(palette.rgb(forCapture: "punctuation.bracket", text: "("), palette.punctuation)
        XCTAssertEqual(palette.rgb(forCapture: "comment", text: "// hi"), palette.comment)
        XCTAssertEqual(palette.rgb(forCapture: "function", text: "solve"), palette.definition)
        XCTAssertEqual(palette.rgb(forCapture: "type", text: "string"), palette.variable3)
        XCTAssertEqual(palette.rgb(forCapture: "text.title", text: "# Hi"), palette.header)
        XCTAssertEqual(palette.rgb(forCapture: "text.uri", text: "https://"), palette.link)

        // Constants, including `null` and `None`, take the atom color.
        XCTAssertEqual(palette.rgb(forCapture: "constant.builtin", text: "false"), palette.atom)
        XCTAssertEqual(palette.rgb(forCapture: "constant.builtin", text: "undefined"), palette.atom)
        XCTAssertEqual(palette.rgb(forCapture: "constant.builtin", text: "null"), palette.atom)
        XCTAssertEqual(palette.rgb(forCapture: "constant.builtin", text: "None"), palette.atom)
        XCTAssertNil(palette.rgb(forCapture: "text", text: "plain"))
    }

    func testSpansInUTF16UnitsColorTheRightCharacters() {
        let code = "// 🌙\nconst x = 1"
        let palette = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 1, green: 2, blue: 3))
        let constRange = (code as NSString).range(of: "const")
        // The moon is one character but two UTF-16 units.
        XCTAssertEqual(constRange.location, 6)
        let spans = [
            AgentCodeHighlightSpan(range: constRange, name: "keyword"),
            // Starts on the moon's second UTF-16 unit: it must not split it.
            AgentCodeHighlightSpan(range: NSRange(location: 4, length: 1), name: "string"),
            // Past the end: ignored.
            AgentCodeHighlightSpan(range: NSRange(location: 0, length: 999), name: "comment"),
        ]
        let attributed = palette.attributedString(code, spans: spans)
        guard let attributed else { return XCTFail("no colored text") }
        XCTAssertEqual(String(attributed.characters), code)
        XCTAssertEqual(color(of: "const", in: attributed), palette.keyword.color)
        XCTAssertNil(color(of: "🌙", in: attributed))
        XCTAssertNil(color(of: " x", in: attributed))
        XCTAssertFalse(isItalic("//", in: attributed))
    }

    func testCachedResultFollowsThePalette() {
        let code = "const cached = 1"
        let light = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 0, green: 0, blue: 0))
        let dark = NotebookSyntaxPalette.dark(editorNumber: SidebarRGB(red: 0, green: 0, blue: 0))
        guard let first = AgentCodeHighlighter.highlight(code, language: .typescript, palette: light),
              let second = AgentCodeHighlighter.highlight(code, language: .typescript, palette: dark)
        else { return XCTFail(grammarFailure("TypeScript")) }
        XCTAssertEqual(color(of: "const", in: first), light.keyword.color)
        XCTAssertEqual(color(of: "const", in: second), dark.keyword.color)
    }

    func testTypeScriptColorsKeywordNumberAndComment() {
        let code = "const x = 1 // hi"
        let palette = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 1, green: 2, blue: 3))
        let attributed = AgentCodeHighlighter.highlight(code, language: .typescript, palette: palette)

        guard let attributed else {
            return XCTFail(grammarFailure("TypeScript"))
        }
        XCTAssertEqual(String(attributed.characters), code)
        XCTAssertEqual(color(of: "const", in: attributed), palette.keyword.color)
        XCTAssertEqual(color(of: "1", in: attributed), palette.number.color)
        XCTAssertEqual(color(of: "// hi", in: attributed), palette.comment.color)
        XCTAssertTrue(isItalic("// hi", in: attributed))
        XCTAssertFalse(isItalic("const", in: attributed))
    }

    func testPythonColorsDefReturnAndString() {
        let code = "def f(): return \"s\""
        let palette = NotebookSyntaxPalette.dark(editorNumber: SidebarRGB(red: 1, green: 2, blue: 3))
        let attributed = AgentCodeHighlighter.highlight(code, language: .python, palette: palette)

        guard let attributed else {
            return XCTFail(grammarFailure("Python"))
        }
        XCTAssertEqual(color(of: "def", in: attributed), palette.keyword.color)
        XCTAssertEqual(color(of: "return", in: attributed), palette.keyword.color)
        XCTAssertEqual(color(of: "\"s\"", in: attributed), palette.string.color)
    }

    func testCallSitesAreColoredLikeNotebookCells() {
        let code = "function solve() { return console.log(1) }\nrun()"
        let palette = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 1, green: 2, blue: 3))
        guard let attributed = AgentCodeHighlighter.highlight(code, language: .typescript, palette: palette) else {
            return XCTFail(grammarFailure("TypeScript"))
        }
        XCTAssertEqual(color(of: "solve", in: attributed), palette.definition.color)
        // A call keeps at most the plain `@variable` color, as in a cell.
        XCTAssertNotEqual(color(of: "run", in: attributed), palette.definition.color)
        XCTAssertNotEqual(color(of: "console", in: attributed), palette.builtin.color)
        XCTAssertEqual(color(of: "log", in: attributed), palette.property.color)
    }

    func testPythonCallsAndBooleansMatchCells() {
        let code = "def f(): return print(len(x), True)"
        let palette = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 1, green: 2, blue: 3))
        guard let attributed = AgentCodeHighlighter.highlight(code, language: .python, palette: palette) else {
            return XCTFail(grammarFailure("Python"))
        }
        XCTAssertEqual(color(of: "f(", in: attributed), palette.definition.color)
        XCTAssertNotEqual(color(of: "print", in: attributed), palette.definition.color)
        XCTAssertNotEqual(color(of: "len", in: attributed), palette.definition.color)
        XCTAssertEqual(color(of: "True", in: attributed), palette.keyword.color)
        XCTAssertTrue(isBold("True", in: attributed))
    }

    func testKeywordsAndOperatorsAreBoldLikeCells() {
        let code = "const x = 1 // hi"
        let palette = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 1, green: 2, blue: 3))
        guard let attributed = AgentCodeHighlighter.highlight(code, language: .typescript, palette: palette) else {
            return XCTFail(grammarFailure("TypeScript"))
        }
        XCTAssertTrue(isBold("const", in: attributed))
        XCTAssertTrue(isBold("=", in: attributed))
        XCTAssertFalse(isBold("1", in: attributed))
        XCTAssertFalse(isBold("// hi", in: attributed))
        XCTAssertTrue(isItalic("// hi", in: attributed))
    }

    func testRefinedNamesFollowTheSyntaxTree() {
        XCTAssertEqual(
            AgentCodeHighlighter.refinedName("function", parentType: "call_expression", grandparentType: nil, text: "f"),
            "function.call")
        XCTAssertEqual(
            AgentCodeHighlighter.refinedName(
                "function.method", parentType: "member_expression", grandparentType: "call_expression", text: "log"),
            "method.call")
        XCTAssertEqual(
            AgentCodeHighlighter.refinedName("function", parentType: "function_declaration", grandparentType: nil, text: "f"),
            "function")
        XCTAssertEqual(
            AgentCodeHighlighter.refinedName("variable.builtin", parentType: nil, grandparentType: nil, text: "this"),
            "variable.self")
        XCTAssertEqual(
            AgentCodeHighlighter.refinedName("constant.builtin", parentType: nil, grandparentType: nil, text: "false"),
            "boolean")
        XCTAssertEqual(
            AgentCodeHighlighter.refinedName("constant.builtin", parentType: nil, grandparentType: nil, text: "null"),
            "constant.builtin")
    }

    func testPartialFenceHighlightsWithoutCrashing() {
        let palette = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 0, green: 0, blue: 0))
        let partial = AgentCodeHighlighter.highlight("function f(", language: .typescript, palette: palette)
        XCTAssertNotNil(partial)
        XCTAssertEqual(String(partial!.characters), "function f(")
    }

    func testLongCodeStaysPlain() {
        let palette = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 0, green: 0, blue: 0))
        let long = String(repeating: "const x = 1\n", count: 2_000)
        XCTAssertGreaterThan(long.utf16.count, AgentCodeHighlighter.maxLength)
        XCTAssertNil(AgentCodeHighlighter.highlight(long, language: .typescript, palette: palette))
    }

    func testNonASCIITextBeforeATokenStillColorsIt() {
        let code = "// café\nconst x = 1"
        let palette = NotebookSyntaxPalette.light(editorNumber: SidebarRGB(red: 0, green: 0, blue: 0))
        let attributed = AgentCodeHighlighter.highlight(code, language: .typescript, palette: palette)
        guard let attributed else {
            return XCTFail(grammarFailure("TypeScript"))
        }
        XCTAssertEqual(color(of: "const", in: attributed), palette.keyword.color)
    }

    // MARK: - Helpers

    private func grammarFailure(_ language: String) -> String {
        let bundle = Bundle.main.url(
            forResource: "TreeSitter\(language)_TreeSitter\(language)", withExtension: "bundle")
        return "\(language) grammar unavailable; bundle \(String(describing: bundle)); main \(Bundle.main.bundleURL)"
    }

    private func color(of needle: String, in attributed: AttributedString) -> Color? {
        guard let range = characterRange(of: needle, in: attributed) else { return nil }
        return attributed[range].runs.first?.foregroundColor
    }

    private func isItalic(_ needle: String, in attributed: AttributedString) -> Bool {
        guard let range = characterRange(of: needle, in: attributed) else { return false }
        return attributed[range].runs.contains {
            $0.inlinePresentationIntent?.contains(.emphasized) == true
        }
    }

    private func isBold(_ needle: String, in attributed: AttributedString) -> Bool {
        guard let range = characterRange(of: needle, in: attributed) else { return false }
        return attributed[range].runs.contains {
            $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        }
    }

    private func characterRange(of needle: String, in attributed: AttributedString) -> Range<AttributedString.Index>? {
        let text = String(attributed.characters)
        guard let range = text.range(of: needle) else { return nil }
        let start = attributed.characters.index(
            attributed.startIndex, offsetBy: text.distance(from: text.startIndex, to: range.lowerBound))
        let end = attributed.characters.index(
            attributed.startIndex, offsetBy: text.distance(from: text.startIndex, to: range.upperBound))
        return start..<end
    }
}
