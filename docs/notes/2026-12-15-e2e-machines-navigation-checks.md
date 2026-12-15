## 2026-12-15, machine, navigation and device checks as e2e tests (#1199)

Goal: turn by-hand check lines that need no Apple device into Playwright
tests that run on Linux (audit of #1199, #1200, #1201 and the #1205 triage).

Done, in `e2e/`:

- `machines.spec.ts`: while the machine is away, `a`, typing in a cell and the
  toolbar's Insert Code Cell do nothing (as `b` and `dd` already did). New
  test: a machine that answers 404 to the rooms list shows "Journals aren’t
  available on this server." `mount-proxy.ts` gained `roomsStatus` and
  `setRoomsStatus()` for it.
- `run-params.spec.ts`: Stop during a long Run with Parameters closes the
  sheet and the run's kernel leaves `/api/kernels`.
- `duckdb-console.spec.ts`: Open Recent Console from the palette brings back the
  name and statements, and Run All Again runs them.
- `journal-phone.spec.ts`: the two phone tests moved out of `journal.spec.ts`,
  and the file joins `RESPONSIVE_WEBKIT_SPECS`, so the iPad and iPhone WebKit
  projects run it. `anywidget-examples.spec.ts` (06 Widgets after Run All, with
  taps on touch) is routed the same way.
- `examples.spec.ts`: 07 UI Frameworks (React table sorts, Preact counts, Lit
  moon moves; the frameworks load from esm.sh, so it needs the network) and 08
  Device Run All with no cell failing.
- `device-remote.spec.ts`: a permission-free browser fallback test (confirm in
  the modal, file pick dismissed), which also runs on WebKit, and a second page
  on the same kernel whose app is never asked.
- `variables-inspector.spec.ts`: Expand all / Collapse all dim when disabled, and
  have their tooltips, in light and dark.
- `agent-settings.spec.ts`: the OpenAI-compatible provider's blank Model and
  Server, the key field, and Test against a stand-in server.
- `served.spec.ts`: Open Sample Notebook and Save after the `_xsrf` cookie is
  cleared; kernel.html is sent revalidated and hashed assets are cacheable
  (one server only, so the old-then-new update is not covered).

Not done: password and JupyterHub sign-in (need a real `jupyter_server` and
`jupyterhub`, which CI doesn't install and which I didn't add), the Firefox
shortcut overlay (needs a macOS runner), and the WebKit runs, which can't
launch here (the new touch routes are unrun).
