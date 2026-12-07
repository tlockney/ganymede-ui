## 2026-12-06, API Reference in the browser web app (#1178)

The Mac and iPad apps list the offline API reference in their sidebar and
open it in a tab. The browser web app now has the same: a Reference index in
its sidebar, the reference in the main view, and Copy and Insert on the
examples. Web only; `apple/` and the apps' path (`webkit` handler,
`chrome=native`) are untouched.

### What was built

- **Index.** `src/lib/reference-index.ts` fetches `reference-index.json`
  relative to the page (`document.baseURI`), once, the first time the
  Reference shows, and validates its shape. `filterReferenceIndex` mirrors
  `ReferenceIndex.swift`: fold case and accents, drop whitespace and dots,
  a page whose label matches keeps all its entries, otherwise only the
  matching entries. A missing or malformed index (the dev server has none)
  shows "API reference isn’t bundled in this build."
- **Sidebar.** `ReferenceIndexList` is the list and filter. On both
  sidebars it is a collapsible "API Reference" section (on a machine's, under
  the Files tab, with no fifth place tab), collapsed by default (a button with
  `aria-expanded`/`aria-controls`). It stays mounted once shown, so the
  filter survives a collapse. `Sidebar` shows none without
  `onOpenReference`, which only the page's own sidebar (not `chrome=native`)
  is given.
- **Main view.** `ReferencePane` is a header (API Reference, the page's
  label, Close) over one `<iframe>` of
  `reference.html?page=<id>&theme=<light|dark>#<anchor>` (`referenceUrl`;
  `reference.html` reads `?theme=` through `installReferenceTheme`).
  `App` keeps `reference` state; each pick is a new object, and the pane
  sends the one frame there with `contentWindow.location.replace`, so the
  browser's history gets no entry per pick. The notebook under it stays
  mounted: `.content.reference-open` makes its other children
  `visibility: hidden`, which keeps layout and scroll and removes them from
  focus and the accessibility tree (`display: none` can reset a scroller).
  A later light/dark change reaches the frame as a `ganymede-theme` event,
  not a reload. Opening another notebook or console closes the view.
  The palette's Show API Reference (`show-reference`, browser only, also a
  page command that answers false under `chrome=native`) opens it at the
  first page.
- **Insert.** In `reference.ts`, `frameExamplePost` returns a poster to a
  same-origin parent; `exampleActions` uses it for Insert only when there
  is no `webkit` handler, and Copy keeps the clipboard (the frame has
  `allow="clipboard-write"`). It posts
  `{type:'ganymede-reference-example', action, code, language}` to
  `location.origin`. The page also posts `{type:'ganymede-reference-page',
page}` after each render, which lets the pane label follow the frame's
  own page switcher and re-send Insert's enabled state once the buttons
  exist (the frame's `load` comes before the async render).
  `ReferencePane` accepts a message only if `event.origin ===
location.origin` and `event.source === iframe.contentWindow`, then
  `parseFrameMessage` re-checks the shape and the size (100 KiB of UTF-8,
  the apps' `APIReferenceExampleMessage` cap, non-empty). `App` inserts
  (`controller.insert('code', code)`, as `insert-snippet` does) only when
  the shown notebook's language (kernelspec first, then the file's, as
  `PageState.kernelLanguage`) is `typescript` or `ts`, and it is neither
  read-only nor a journal; the same test sets
  `__ganymedeReference.setInsertEnabled`. A successful insert closes the
  view; a refused one leaves it.

### Decisions

- A frame over `visibility: hidden` content rather than a second route or
  `display: none`/unmounting: the brief wants kernel, scroll and Insert to
  keep working, and the notebook pane's state is not cheap to rebuild.
- The language gate is the notebook's, not the example's: the apps check
  the notebook, and examples written in other languages exist.
- `reference.ts` imports the message constants from the small
  `reference-frame.ts`, so the app's main bundle doesn't pull in the
  reference renderer.
- No reload on a scheme change; `location.replace` for navigation.

### Tested

Vitest: `reference-index`, `reference-frame`, `reference`
(framed, not framed, webkit present, the page message), `Sidebar` (collapsed
by default, lazy fetch, filter parity, pick, missing index, machine tab),
`ReferencePane` (one frame reused, scheme, Insert state sync, origin,
source, shape, size, Copy, closed) and `App` (palette, native refusal, sidebar
pick, TypeScript insert, Python, read-only, refused cell, bad messages).
Playwright `e2e/reference-browser.spec.ts` (Chromium, in-browser TypeScript
kernel, so it needs no server): sidebar section, filter, open an entry,
Insert into a TypeScript notebook and see the new cell. The sandbox has no
`ganymede` binary, so it ran with global setup skipped, which this spec
doesn't use. It caught that the sidebar section and the pane both had the
landmark name "API Reference"; the section is now "API Reference contents".
WebKit was not run here.

### Pre-push review fixes

- **Offline index.** `reference-index.json` is in the workbox `globPatterns`
  (`vite.config.ts`); before, offline the sidebar said it wasn't bundled.
  e2e `offline` test: precache holds it and a reload with the network off
  lists the pages. It fails without the glob.
- **Layout.** No fifth place tab (four labels truncated): the same collapsed
  section sits under the machine sidebar's Files tab, hidden on the others
  with its filter kept. The ellipsis CSS is gone. The sidebar filter is named
  "Filter API reference index", distinct from the frame's.
- **Theme.** A `storage` event on `ganymede-ui:theme` made the frame drop its
  event override, so its `?theme=` (the scheme when it was made) won. The
  pane now says its scheme again after each such event (one tick later, after
  the frame's own handler) and on every frame load.
- **History.** A framed `reference.html` replaces its history entry on a page
  switch instead of pushing, so Back after Close leaves nothing hidden.
- **Close first.** An outline pick, Go to Cell and Find (and next/previous)
  show the notebook before acting.
- **Nit.** `exampleActions` passes its own `win` to `frameExamplePost`.
- **Tests added** (each fails with its fix reverted): journal refused,
  console-for-console closes, outline/Go to Cell/Find close, `afterPick` on a
  narrow window, Escape in the filter stopping propagation, cached-path page
  post, replaceState when framed, storage/load scheme resend, and in the e2e
  the notebook's `.jp-Cell` hidden and Tab from Close staying out of it.
