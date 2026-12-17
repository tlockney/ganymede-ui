## 2026-12-17, Native sidebar caption follows the page's server-stopped state (#1464)

Follow-up to #1427 / #1466. The page's banner says "_machine_'s server isn't
running." at once on a 1001 `server shutting down` close, or 30 s after its
room drops; the native Files caption turned only after ~30-40 s of failed
`api/status` polls, so the two disagreed for a while.

- Page: `PageState.serverStopped` (`src/lib/native.ts`) is the `stopped` of
  `useServerStopped` in `NotebookPane`, reported through the controller
  (beside `offlineEdits`) into `App.tsx`'s posted state. The hook call moved
  above the controller effect so the report can use it. `shown` is already a
  dependency of the posting effect, so a change posts. The journal view
  (`JournalView`) has no separate path into `shown`, but it is drawn by
  `NotebookPane` over the same room, whose value covers it; JournalView's own
  `useServerStopped` only feeds its banner.
- Native: `PageState.serverStopped` (`Bool?`, absent from an older page).
  `PageModel.update(_:)` calls `reachability.pageReported(serverStopped:for:)`
  when the value (nil as false) differs from the previous state's and the
  page's `place` is a machine; it only calls on a change, so a page that keeps
  posting other state doesn't re-mark a machine a poll has cleared.
  `PageModel.reachability` defaults to `PlaceReachability.shared`; tests
  replace it.
- `PlaceReachability.pageReported`: `true` marks the machine stopped and
  unreachable at once (starting the outage clock if it has none); `false`
  clears the flag, the clock and the last failure, so a stale clock can't
  re-mark it at the next failed poll, and leaves `reachable` to the next poll.
  A machine that isn't watched (no poll task) is ignored, so `watch` stays the
  authority on which machines have state. A successful poll still clears the
  flag.
- Several pages of one machine (tabs): any page's `true` marks it; a page's
  change to `false` clears it, and failed polls mark it again after 30 s if it
  is still down.
- docs/apps-machines.md: the caption follows the page at once (still under
  the section's Unreleased note).
- Tests: `NotebookPane.test.tsx` (the report flips on a stopped room and back),
  `App.test.tsx` (posted state includes `serverStopped`), `PlaceTests.swift`
  (marks at once, a poll clears it, the page's false clears it and the clock,
  unwatched and this device ignored), `PageModelTests.swift` (the hop on
  change only, no machine place does nothing), `PageStateTests.swift`
  (decoding). `apple/` can't build in the cloud container this was written
  in, so the Swift was read, not run.
