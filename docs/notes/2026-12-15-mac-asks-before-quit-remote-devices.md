## 2026-12-15, Mac asks before quitting while other devices are connected (#1384)

Part of #782 (decision 1).

- `RemoteConnectionGuard` (new, `apple/Sources/Ganymede`): reads
  `remote_connections` from the app's own server's `/api/status` with a
  1 s timeout. The server counts open WebSockets from other machines,
  including tailnet devices that reach the app through `tailscale serve`
  (admitted by tailnet identity although the proxy forwards them from
  loopback); a connection from this Mac, an SSH port forward included,
  counts as local. `applicationShouldTerminate` asks after the
  unsaved-edit prompts, so a cancel there skips it.
- Settings > Tailnet asks before anything that restarts the server and so
  disconnects them: turning sharing off (the toggle, or emptying the login
  list) and, while sharing stays on, changing the login list. The choice is
  the pure `tailnetAction(wasSharing:share:allow:currentAllow:backgroundOwnsTailnet:)`;
  nothing is asked when the background server owns tailnet serving, since
  the app restarts nothing then. A change made while a question is open is
  ignored, and the answer is dropped if sharing was turned off meanwhile.
- Prompts: "N devices are using this Mac's notebooks." plus the
  consequence ("Quitting disconnects them and stops their kernels.",
  "Turning off sharing ...", "Changing who can connect restarts sharing and
  disconnects them."), with **Quit** / **Turn Off** / **Restart** and
  **Cancel**. Return and Escape both press Cancel: going ahead ends other
  people's work, so it needs a click. A button has one key equivalent, so
  giving Cancel Return drops the Escape `NSAlert` gives a button titled
  "Cancel"; a local key-down monitor, live only while the alert runs,
  presses Cancel on Escape.
- A missing field (older server), a failed or slow request, a bad body or
  a count of 0 all skip the prompt, so the app behaves as before.
- Needs a Ganymede server with tlockney/ganymede#1135 (newer than v0.21.0)
  and a `GANYMEDE_REF` bump to take effect; until then the field is absent
  and nothing asks (the app quits without asking).
- Logic is in pure functions and `confirm` takes `fetch` and `ask`
  closures, with XCTests (`RemoteConnectionGuardTests`): field missing, 0,
  1, many, non-integer, malformed JSON, the request, which tailnet changes
  ask, Escape, and that `confirm` asks only when the count is above 0.
  Not built or run here (no Swift on this Linux box).
