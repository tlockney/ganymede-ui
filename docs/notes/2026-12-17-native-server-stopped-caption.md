## 2026-12-17, Native sidebar captions say the server isn't running (#1427)

Follow-up to #1383 (the page's "server isn't running" banner). The native
Files sidebar under an unreachable machine (`NativeChrome.swift` on the Mac,
`IPadChrome.swift` on iPad and iPhone) said "“m” is offline. Reconnecting…"
for as long as the machine was down.

- The rule is the page's 30 s one: after 30 s of the machine being down the
  caption reads "“m”’s server isn't running." (no name: "The server isn't
  running."), the banner's words. `ReachabilitySchedule.serverStoppedAfterSeconds`
  holds the 30; it must match `SERVER_STOPPED_AFTER_MS` in
  `src/lib/room-stopped.ts`.
- `PlaceReachability.recorded(_:for:at:)` starts a machine's clock at its first
  failed poll, marks it stopped (`serverStopped`, observed, so the sidebar
  updates) at the first failed poll at or after 30 s, and clears both on an
  answer. Failed polls back off (1, 2, 4, 8, 16, 30 s), so they land at about
  0, 1, 3, 7, 15 and 31 s: the caption turns at about 31 s, not at 30.
  `watch` drops a machine's clock and flag with its reachability.
  `MachineOfflineCaption.text(machineName:serverStopped:)` builds the line for
  both sidebars.
- The page's other path, a 1001 `server shutting down` close, isn't mirrored.
  That signal belongs to a notebook room, and the sidebar has none: it watches
  the machine through `api/status` on the mount, which can't tell a stopped
  server from a gone machine (a refused or timed-out request looks the same).
- No Retry button: the sidebar's poll loop keeps running, and the page's
  Retry stays on the page.
- Tests (`PlaceTests.swift`): the flip at 30 s and not at 29 s, the clear on
  an answer and a new outage's own clock, a mid-outage answer resetting the
  clock, this device and unknown machines never stopped, `watch` dropping a
  machine clearing it, the four caption strings, and a test that reads
  `src/lib/room-stopped.ts` and checks `SERVER_STOPPED_AFTER_MS` equals
  `serverStoppedAfterSeconds`. `apple/` can't build in the cloud container
  this was written in, so the tests were read, not run.
