## 2026-12-08, A password machine's failed connection says why (#1277)

Follow-ups from the review of #1276 (password sign-in for standard Jupyter
machines, #706).

- **Edit.** A saved password remote whose mount failed said "Not connected
  to this machine yet." in its capabilities section for good. It now shows
  `AppModel.machineFailure(for:)` when there is one, and the "yet" text only
  while no connection has been tried or one is still being made.
  `machineFailures` was `@ObservationIgnored`, so the footer wouldn't have
  changed while the editor stayed open; it is observed now, and written only
  when it changes, since every machine sync passes through it.
- **Terminal.** A failed mount's message ends with the error's own text,
  which has no closing period, so the window read "…: the server has
  stopped Check Settings (⌘,)." `Remote.failureSentence` ends it with a
  period unless it already ends a sentence; Edit uses it too.
- **Tests.** `RemoteStoreTests.testAFailureReadsAsASentence` covers the
  helper. The two views are view glue and aren't unit tested; the earlier
  dev log (2026-12-07-machine-password-sign-in.md) lists them under "Not
  tested".
