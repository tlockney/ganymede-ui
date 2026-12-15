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
- The immediate path needs a Ganymede release with ganymede#1135 (the
  shutdown close); no release has it. The 30 s fallback covers older
  servers and crashes.
- The existing e2e (`machines.spec.ts`, machine away) still passes as is: a
  proxy that drops connections sends no 1001, so it shows "Reconnecting…"
  for its first 30 s. The shutdown path is covered by unit tests, as the
  e2e proxy can't send a 1001 close.
