## 2026-12-15, Mac asks before quitting while other devices are connected (#1384)

Part of #782 (decision 1).

- `RemoteConnectionGuard` (new, `apple/Sources/Ganymede`): reads
  `remote_connections` from the app's own server's `/api/status` (the
  count of open WebSockets from non-loopback peers) with a 1 s timeout.
  `applicationShouldTerminate` asks after the unsaved-edit prompts, so a
  cancel there skips it. Settings › Tailnet asks the same before turning
  sharing off (the toggle, or emptying the login list).
- The prompt is "N devices are using this Mac's notebooks." with the
  action's consequence, Quit or Turn Off, and Cancel. Cancel takes Return
  and Escape: going ahead ends other people's work, so it needs a click.
- A missing field (older server), a failed or slow request, a bad body or
  a count of 0 all skip the prompt, so the app behaves as before.
- Not covered: changing the login list while sharing stays on also
  restarts the server, and does not ask.
- Needs a Ganymede release with tlockney/ganymede#1135 and a `GANYMEDE_REF`
  bump to take effect; until then the field is absent and nothing asks.
- Logic is in pure functions with XCTests (`RemoteConnectionGuardTests`):
  field missing, 0, 1, many, non-integer, malformed JSON, and the request.
  Not built or run here (no Swift on this Linux box).
