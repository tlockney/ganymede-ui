## 2026-12-19, Agent transcript crash during layout (#1515)

The Mac app (0.22.0, macOS 27.2.1) crashed while the built-in agent built a
new notebook. AppKit threw from `_postWindowNeedsUpdateConstraints`: the
window had asked for more Update Constraints passes than it has views. The
request came from SwiftUI's `LazyLayoutViewCache.invalidateSize`, inside
`NSHostingView.layout`.

- The agent inspector's transcript was the only lazy stack on screen. Its
  rows change height on every streamed snapshot (Markdown, tool-call
  disclosure groups, edit cards, the approval card's `ViewThatFits`), and a
  new message or edit also scrolls to the bottom. A lazy stack that resizes a
  row while the window lays out asks for one more constraints pass each time.
- The transcript is now a plain `VStack` in its `ScrollView`. A transcript
  is a few dozen rows, so laying them all out is cheap, and a plain stack
  sizes its rows within the one layout pass.
- `AgentTranscriptLayoutTests` hosts the inspector in a window and streams a
  growing reply, tool calls and edit cards while the window changes width.
- Apple's forums report the same exception from inspector panels on macOS
  26 and later; there is no fix from Apple to wait for.
