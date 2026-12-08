## 2026-12-08, A notebook opened while connecting closes when the new server arrives (#1282)

While a connection to another server is slow, the old backend still serves the page, so a person can open a notebook on it. Connecting cleared the open path only when it started, so a notebook opened afterwards survived the new backend's arrival: the pane re-keyed to the new backend and asked it for the same path, which it may not have.

When the new backend arrives, the connect effect in `App.tsx` now closes whatever was opened meanwhile: it clears the open path, and the DuckDB console's folder, unless a `?open=` launch or a console tab's own launch is waiting to open. The close is the normal pane unmount, so a dirty notebook's last save is handed off through the old backend's services (#792) and its edits are not lost; there is no save prompt. A failed connection still leaves the old backend and what is open on it alone.

A console opened in that window carried over the same way (`open-console` and `new-duckdb-console` work on the old backend), so it closes too.

The #1226 tests (a command asked on the old server while the Unsaved edits dialog is up) changed with this: the arriving backend now closes the notebook and the dialog, so they assert the dialog is gone, no pane or console is shown, the command's target is not opened and nothing is discarded. New tests in `App.test.tsx` cover a notebook opened while the new server is slow (closes, new server never asked to load it, dirty edits not discarded), a failed connection (the notebook stays) and a console opened meanwhile. The `?open=` first connection is covered by the first step of each of these tests, and by the existing launch tests.
