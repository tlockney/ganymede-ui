## 2026-12-17, Stale background server: ask once after an unreadable check (#1441)

**Problem.** `ThisMacChecks` forgot every handled stale pid whenever
`staleBackgroundServer()` returned nil, but nil also meant "couldn't tell": the
2 s `launchctl print` timeout, `launchctl` failing to run, an unreadable or
invalid `jpserver-<pid>.json`, a failed live-loopback check. After **Later**,
one such check followed by a normal one asked about the same process again,
against the docs' "once per process per app run".

**Three states.** `BackgroundServerJobProbe.jobState()` now answers
`.running(pid:)`, `.notRunning` (a completed `launchctl`, any exit status) or
`.unknown` (it couldn't run or timed out). `staleBackgroundServer(in:)` returns
a `StaleBackgroundServerCheck`: `.stale`, `.notStale(jobPID:)` or `.unknown`.
`handle(_:)` leaves `handledStalePIDs` alone on `.unknown`, and on `.notStale`
forgets every pid except the one launchd still names. The scan path uses only
`.running`. `BackgroundServerJobState(launchctlOutput:)` is the pure mapping
from a completed run, tested without launchd.

**Pipe.** `jobState()` waited for `launchctl` to exit before reading its pipe,
so large output could fill the pipe and stall the child until the timeout. It
now reads on a background queue, as `AppTailnet` does, and a timeout terminates
the child and answers `.unknown`.

**Test.** `testAppModelConfiguresTheStaleServerHandling` greps `AppModel.swift`,
so a commented-out call passed. It now ignores comment lines, and `AppModel`
asserts `isStaleServerHandlingConfigured` right after the call, so a debug
launch (the UI tests) fails if the call is lost.

Not built or run here (no macOS); CI's macOS job runs the XCTests.
