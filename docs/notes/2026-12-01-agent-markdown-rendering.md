## 2026-12-01, Render built-in Agent assistant output as GFM Markdown (#1117)

Fixed assistant replies in the built-in Agent panel rendering raw Markdown syntax (`**bold**`, inline `` `code` ``, GFM pipe tables, lists, headings, and fenced code blocks) as literal plain text across both the native Apple inspector (macOS and iPadOS) and the web Agent panel, and removed trailing blank-line gaps before tool-call rows.

### What changed

- **Apple native inspector (`apple/Sources/Ganymede/AgentMarkdown.swift`, `AgentInspector.swift`, `apple/project.yml`):**
  - Added a pure-Swift GFM block parser (`AgentMarkdownParser`) supporting headings, paragraphs, fenced code blocks (including unclosed streaming fences), GFM pipe tables with column alignments (`:---`, `:---:`, `---:`), empty cells, escaped/code-span pipes, bullet/ordered/task lists with nesting and continuations, blockquotes (depth-capped), and thematic breaks.
  - Added `AgentMarkdownInline` built on Foundation's `AttributedString(markdown:options:)` (`.inlineOnlyPreservingWhitespace`) with `<br>` normalization outside inline code spans, monospaced inline-code styling, and link-scheme filtering allowing only `http`, `https`, and `mailto` URLs (stripping `javascript:`, `file:`, `ganymede://`, and `data:` links).
  - Added native SwiftUI `AgentMarkdownView` (including a width-aware `Grid` table that wraps 2–3 column tables inside the inspector width and scrolls wider tables horizontally) and wired `AgentMessageRow` in `AgentInspector.swift` to render assistant replies through it while keeping user prompts plain text and omitting whitespace-only text blocks.
  - Registered `Sources/Ganymede/AgentMarkdown.swift` in both `GanymedeTests` and `GanymedeTests-iOS` in `apple/project.yml`.
- **Web Agent panel (`src/components/AgentMarkdown.tsx`, `AgentPanel.tsx`, `src/styles/app.css`):**
  - Added synchronous, zero-`innerHTML` GFM Markdown rendering in `AgentMarkdown.tsx` walking `@codemirror/lang-markdown`'s existing Lezer syntax tree into React elements (zero new dependencies, stays inside the lazy `assets/agent-*.js` chunk).
  - Preserved empty table cells, column alignments, escaped pipes, `<br>` tags inside cells, nested multi-line blockquotes and code blocks, reference links, and streaming unclosed fences; blocked raw HTML/XSS, unsafe link schemes, and remote image auto-loading.
  - Updated `AgentPanel.tsx` to render assistant replies with `AgentMarkdown`, keep user messages plain text (`white-space: pre-wrap`), and omit whitespace-only text blocks above tool calls; added compact theme-token styles for `.agent-md` in `src/styles/app.css`.

### What was verified

- Added React unit tests in `src/components/AgentMarkdown.test.tsx` and `src/components/AgentPanel.test.tsx`, and Swift XCTests in `apple/Tests/GanymedeTests/AgentMarkdownTests.swift`.
- Verified `npm run check`, `npm test`, and `npm run build` (confirming `AgentMarkdown` stays in the lazy `assets/agent-*.js` chunk outside the Workbox precache), plus macOS and iOS CI test runs on the PR.
