import Foundation
import SwiftUI
import XCTest

final class AgentMarkdownTests: XCTestCase {
    func testParsesNotebookSummaryWithParagraphsTableAndBulletList() {
        let markdown = """
        It's a small **TypeScript** notebook running on the `cdp-kernel`. Eight cells: 4 Markdown, 4 code.

        **What it does, in order**

        | Cell | Type | Content |
        |---|---|---|
        | 0 | code | Hello-world — starter cell. |
        | 4 | code | Renders a Markdown table from `moons` via `jupyter.md\\`...\\`` (has saved output). |
        | 7 | markdown | "Next" — points at the **H** shortcut key. |

        **Things worth noticing**

        - It demos three display mechanisms: plain expression output, `jupyter.md`, and `jupyter.svg`.
        """

        let blocks = AgentMarkdownParser.parse(markdown)
        XCTAssertEqual(blocks.count, 5)

        XCTAssertEqual(
            blocks[0],
            .paragraph("It's a small **TypeScript** notebook running on the `cdp-kernel`. Eight cells: 4 Markdown, 4 code.")
        )
        XCTAssertEqual(blocks[1], .paragraph("**What it does, in order**"))
        XCTAssertEqual(
            blocks[2],
            .table(
                headers: ["Cell", "Type", "Content"],
                alignments: [.leading, .leading, .leading],
                rows: [
                    ["0", "code", "Hello-world — starter cell."],
                    ["4", "code", "Renders a Markdown table from `moons` via `jupyter.md\\`...\\`` (has saved output)."],
                    ["7", "markdown", "\"Next\" — points at the **H** shortcut key."],
                ]
            )
        )
        XCTAssertEqual(blocks[3], .paragraph("**Things worth noticing**"))
        XCTAssertEqual(
            blocks[4],
            .list([
                AgentMarkdownListItem(
                    orderedNumber: nil,
                    taskChecked: nil,
                    indent: 0,
                    text: "It demos three display mechanisms: plain expression output, `jupyter.md`, and `jupyter.svg`."
                ),
            ])
        )
    }

    func testTrimsTrailingBlankLinesAndIgnoresWhitespaceOnlyInput() {
        XCTAssertEqual(
            AgentMarkdownParser.parse("I'll take a look at the notebook.\n\n"),
            [.paragraph("I'll take a look at the notebook.")]
        )
        XCTAssertEqual(AgentMarkdownParser.parse("   \n\n\t  "), [])
    }

    func testParsesHeadingsFencesThematicBreaksAndBlockquotes() {
        let markdown = """
        # Intro to C#
        ### Closed heading ###

        > Line 1
        >
        > - Quoted item

        ```ts
        const x = 1;
        ```

        ---

        ~~~python
        def streaming_unclosed():
            return 42
        """

        let blocks = AgentMarkdownParser.parse(markdown)
        XCTAssertEqual(
            blocks,
            [
                .heading(level: 1, text: "Intro to C#"),
                .heading(level: 3, text: "Closed heading"),
                .blockquote([
                    .paragraph("Line 1"),
                    .list([
                        AgentMarkdownListItem(
                            orderedNumber: nil,
                            taskChecked: nil,
                            indent: 0,
                            text: "Quoted item"
                        ),
                    ]),
                ]),
                .codeBlock(language: "ts", code: "const x = 1;"),
                .thematicBreak,
                .codeBlock(language: "python", code: "def streaming_unclosed():\n    return 42"),
            ]
        )
    }

    func testDoesNotTreatInlineTripleBackticksOrEmphasisAsBlocks() {
        let markdown = """
        ```inline```
        *italic line*
        **bold line**
        """
        XCTAssertEqual(
            AgentMarkdownParser.parse(markdown),
            [.paragraph("```inline```\n*italic line*\n**bold line**")]
        )
    }

    func testParsesTableAlignmentsEmptyCellsCodePipesAndEscapedPipes() {
        let markdown = """
        | Left | Center | Right |
        |:-----|:------:|------:|
        | a | | **c** |
        | `x|y` | `a\\|b` | c\\|d |
        | short |
        | 1 | 2 | 3 | 4 |
        """

        let blocks = AgentMarkdownParser.parse(markdown)
        XCTAssertEqual(
            blocks,
            [
                .table(
                    headers: ["Left", "Center", "Right"],
                    alignments: [.leading, .center, .trailing],
                    rows: [
                        ["a", "", "**c**"],
                        ["`x|y`", "`a|b`", "c|d"],
                        ["short", "", ""],
                        ["1", "2", "3"],
                    ]
                ),
            ]
        )
    }

    func testRejectsMalformedTableDelimitersAndHandlesUnclosedBacktickInTableCell() {
        XCTAssertNil(AgentMarkdownParser.parseTableDelimiterRow("| : | --- |"))
        XCTAssertNil(AgentMarkdownParser.parseTableDelimiterRow("| :: |"))
        XCTAssertNil(AgentMarkdownParser.parseTableDelimiterRow("| -a- |"))

        // Streaming unclosed backtick inside a table row must not swallow the closing pipe.
        XCTAssertEqual(
            AgentMarkdownParser.splitTableRow("| 4 | code | Renders `unclosed |"),
            ["4", "code", "Renders `unclosed"]
        )
    }

    func testParsesNestedOrderedUnorderedAndTaskListsWithContinuations() {
        let markdown = """
        1. First item
           continued line
        2. Second item
           - [x] Done task
           - [ ] Open task
             - Deep nested
        """

        let blocks = AgentMarkdownParser.parse(markdown)
        XCTAssertEqual(
            blocks,
            [
                .list([
                    AgentMarkdownListItem(
                        orderedNumber: 1,
                        taskChecked: nil,
                        indent: 0,
                        text: "First item\ncontinued line"
                    ),
                    AgentMarkdownListItem(
                        orderedNumber: 2,
                        taskChecked: nil,
                        indent: 0,
                        text: "Second item"
                    ),
                    AgentMarkdownListItem(
                        orderedNumber: nil,
                        taskChecked: true,
                        indent: 1,
                        text: "Done task"
                    ),
                    AgentMarkdownListItem(
                        orderedNumber: nil,
                        taskChecked: false,
                        indent: 1,
                        text: "Open task"
                    ),
                    AgentMarkdownListItem(
                        orderedNumber: nil,
                        taskChecked: nil,
                        indent: 2,
                        text: "Deep nested"
                    ),
                ]),
            ]
        )
    }

    func testInlineMarkdownFormatsRunsNormalizesLineBreaksAndSanitizesLinks() {
        XCTAssertTrue(AgentMarkdownInline.isSafeLinkURL(URL(string: "https://ganymede-server.com")!))
        XCTAssertTrue(AgentMarkdownInline.isSafeLinkURL(URL(string: "http://localhost:8888")!))
        XCTAssertTrue(AgentMarkdownInline.isSafeLinkURL(URL(string: "mailto:hi@example.com")!))

        XCTAssertFalse(AgentMarkdownInline.isSafeLinkURL(URL(string: "javascript:alert(1)")!))
        XCTAssertFalse(AgentMarkdownInline.isSafeLinkURL(URL(string: "file:///etc/passwd")!))
        XCTAssertFalse(AgentMarkdownInline.isSafeLinkURL(URL(string: "ganymede://run?path=x.ipynb")!))
        XCTAssertFalse(AgentMarkdownInline.isSafeLinkURL(URL(string: "data:text/html,hi")!))

        XCTAssertEqual(
            AgentMarkdownInline.normalizeLineBreaks("a<br>b<BR/>c<br />d and `<br>`"),
            "a\nb\nc\nd and `<br>`"
        )

        let input = "**TypeScript** on `cdp-kernel` — [Docs](https://ganymede-server.com) and [Bad](ganymede://run?path=evil.ipynb)"
        let attributed = AgentMarkdownInline.attributedString(from: input)

        XCTAssertEqual(String(attributed.characters), "TypeScript on cdp-kernel — Docs and Bad")

        let hasBold = attributed.runs.contains { run in
            String(attributed[run.range].characters) == "TypeScript"
                && run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        }
        XCTAssertTrue(hasBold)

        let hasCode = attributed.runs.contains { run in
            String(attributed[run.range].characters) == "cdp-kernel"
                && run.inlinePresentationIntent?.contains(.code) == true
        }
        XCTAssertTrue(hasCode)

        let links = attributed.runs.compactMap { run -> (String, URL)? in
            guard let url = run.link else { return nil }
            return (String(attributed[run.range].characters), url)
        }
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.0, "Docs")
        XCTAssertEqual(links.first?.1.absoluteString, "https://ganymede-server.com")
    }
}
