## 2026-12-05, iOS kernel-busy UI test: wait longer for Interrupt (#1190)

`IOSWorkspaceUITests.testKernelBusyInterruptAndSettingsRemotesCRUD` failed on
iPad in UI Tests run 47448980933 ("Element did not become enabled:
interrupt-button") and on iPhone in run 47433974588 ("Timed out while
evaluating UI query"), and passed in other runs. The iPad xcresult shows why:
after Run, a single existence check of `interrupt-button` took 12 s and the
next lookup another 7 s, so the 20 s wait ran out after two checks. While the
cell runs, the app's accessibility snapshots are slow on the CI simulators.

The wait is now 45 s. The cell sleeps 60 s, so it is still busy when the test
taps Interrupt.
