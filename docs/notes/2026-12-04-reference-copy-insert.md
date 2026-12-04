## 2026-12-04, Copy and Insert on reference examples (#1186)

Every fenced example on the offline API Reference page now has Copy and
Insert into notebook buttons at its top-right. The native side of the
insert is part 2; this is the web half.

### Part 1: web

`exampleActions(container, post)` in `src/lib/reference.ts` wraps each
`pre > code` in a `div.ref-example` and adds the buttons, reading the
block's text (`textContent`, trailing newline trimmed) and language (its
`language-xxx` class, else `typescript`). A click posts
`{ action: 'copy' | 'insert', code, language }` to `post`, which defaults to
the app's `referenceExample` handler (`referenceExampleHandler()` reads
`window.webkit.messageHandlers.referenceExample`). The renderer calls it
after the highlighting pass, so it runs after the page renders and after
every page change.

Without an app there is no Insert: Copy writes the code with
`navigator.clipboard.writeText` and flips its text to "Copied" for 1.5 s,
or "Copy failed" when the write is rejected or the API is missing.

The page exposes `window.__ganymedeReference.setInsertEnabled(enabled)`
for the app: Insert starts disabled with the title "Open a notebook to
insert", and turns on once the app says its notebook can take one. Copy
stays enabled either way.

`src/styles/reference.css` styles the buttons with the theme's variables.
They show on hover and keyboard focus, and always on touch
(`@media (hover: none)`); no colour is hard-coded, so light and dark
themes both work.

The notebook end is the new `insert-snippet` command (`arg`), which parses
its `{ code, language }` argument (`referenceSnippet` in
`src/lib/native.ts`) and calls the controller's
`insert('code', source)`. That inserts below the active cell, sets the new
cell's `sharedModel` source, puts the notebook in command mode on it, and
doesn't run it. It returns false in a journal, while a room is away, or for
bad JSON.

Tests: `src/lib/reference.test.ts` covers the buttons, the posted
messages, the disabled Insert and the browser's clipboard path;
`src/App.test.tsx` covers `insert-snippet`'s argument and bad JSON;
`src/components/NotebookPane.test.tsx` covers the cell it adds, command
mode, and the journal's refusal.
