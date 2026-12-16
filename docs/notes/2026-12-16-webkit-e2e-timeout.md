## 2026-12-16, WebKit e2e global timeout raised to 45 min (#1437)

The WebKit e2e workflow ran the suite with a 30 min global timeout. The
2026-12-15 nightly took 29.1 min, and on 2026-12-16 both attempts of a
dispatched run (49698274167) stopped at 30.0 min with tests left (111 did
not run on the second). The suite has grown past the budget set in #1198.
The global timeout is now 45 min and the job limit 55 min, 10 min above it
for setup as before. No test changed.
