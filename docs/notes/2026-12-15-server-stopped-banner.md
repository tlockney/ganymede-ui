## 2026-12-15, "Server isn't running" banner with Retry (#1383)

Part of #782. When a connected machine's server goes away, the offline
banner now says why.

- `NotebookRoom` (`src/lib/room.ts`) records a 1001 close with reason
  `server shutting down` (`serverStopped`, `onServerStopped`). It stays set
  through failed retries (1006) until a socket connects again. `reconnect()`
  calls the same y-websocket provider's `connect()`: it opens a socket now
  if none is up or pending, and the backoff retry already scheduled finds
  the socket set and stands down, so there is never a second connection.
- `useServerStopped` (`src/lib/room-stopped.ts`) is the one place that
  decides `stopped` versus `reconnecting`: a shutdown close, or 30 s of the
  room being down. The timer starts when the room goes down, and is cleared
  on reconnect, on unmount and when the room changes (other notebook or
  machine). NotebookPane and JournalView both use it.
- Banner: "_machine_'s server isn't running." (no name: "The server isn't
  running.") and "read-only until it's back", with Retry. No warning about
  unsaved edits: they were saved through the room.
- The immediate path needs a Ganymede server with ganymede#1135 (the
  `1001` close with reason `server shutting down`), which v0.21.0 doesn't
  have. Without it, and after a crash, the banner turns after 30 s.
- A room closed for good (4404 deleted, refused, restarted) never shows
  "isn't running" or Retry: `NotebookRoom.closed` gates the hook, and
  `reconnect()` opens nothing for a closed or disposed room.
- One banner: in the journal view the pane's machine banner stands down and
  the JournalView's banner (which now takes `machineName`) is the only one.
- Tests: unit tests for the room, the hook, both panes and the wiring; e2e
  in `machines.spec.ts` for both paths. `mount-proxy.ts` gained
  `shutdown()`, which writes a 1001 close frame to each machine socket and
  then keeps the machine down; the 30 s path waits for real (no fake clock,
  as the app's own timers matter to the connection).
- `.banner-retry`: a larger target on coarse pointers, and a hover fill from
  `currentColor`, so it shows on the dark journal banner.
- Follow-up: the native sidebar captions in Swift (`NativeChrome.swift`,
  `IPadChrome.swift`) still say "Reconnecting" only.
- Follow-up: the pane's "connection lost" and "kernel died" notices float
  over the top of the pane and cover the banner's Retry button; the e2e
  dismisses the notice first. Worth moving the notices below the banners.
