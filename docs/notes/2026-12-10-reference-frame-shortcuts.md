## 2026-12-10, API Reference frame shortcuts test and ⌃⌥0 over an open inspector (#1259)

Follow-ups from the review of the browser API Reference (#1255).

⌃⌥0 with the reference up used to close the reference and toggle the inspector, so with the inspector already open under the reference the press closed both, and the person saw only "back to the notebook". `toggleInspector` in `src/App.tsx` now reads the reference through a ref: with the reference up it closes it and leaves the inspector shown (open or not before); with no reference it toggles as before. The Mac's Toggle Inspector menu command goes through the same function.

Tests:

- `e2e/reference-browser.spec.ts` has a case that focuses the reference frame and presses ⌃⌥0 there. The frame's keydown is forwarded to the app, the reference closes and the inspector opens; a second time with the inspector open it stays open; with no reference the key hides it. In Chromium it fails without the key code forwarding in `ReferencePane.tsx` (the `keyCode` in the init dictionary and the `defineProperty` fallback removed together), because the shortcut matcher reads the key code, and it fails without the `toggleInspector` change. Chromium honors `keyCode` in `KeyboardEventInit`, so the `defineProperty` branch on its own is only exercised by engines that don't; the spec also runs in the WebKit e2e workflow.
- `src/App.test.tsx`: the ⌃⌥0 case now checks the inspector stays open when the reference closes over it, then that the key hides it; its comment says so.
