## 2026-12-15, keyboard shortcuts overlay: guard proof and ref fix (#1248)

- The Mac sidebar-focus test was not a guard: with `makeFirstResponder(web)`
  removed from `KeyboardShortcutsCommand`, the old test (open from Help with
  the sidebar focused, Esc closes) still passed (UI Tests run 49608559484 on
  `claude/project-thread-30ljaj-1248-guard`). It now also types `zen` and
  asserts the overlay's filter field holds it, which needs the web view to be
  first responder.
- `overlayOpenRef` in `App.tsx` was set during render, so two `show-shortcuts`
  calls before the next render both saw the old value. The open and close
  callbacks now update the ref where they set the state; a unit test sends two
  commands in one `act`.
