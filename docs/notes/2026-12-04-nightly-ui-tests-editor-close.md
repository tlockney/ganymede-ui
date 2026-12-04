## 2026-12-04, Nightly UI tests: close iPad editors through their tab (#1190)

Three iPad UI tests have failed every night since 2026-11-30 because they tap
`editor-close-button`, which no longer exists on iPad:

- `IOSWorkspaceUITests.testIPadFileStackSurvivesNotebookReturnAndPanelKeyboardDismisses`
- `IOSWorkspaceUITests.testLineNumberGutterAndDuckDBConsoleChurn`
- `IOSConnectedMachineUITests.testConnectedMachineFilesTerminalsLinksAndDevicePrompts`

Cause: since the iPad tab strip (#1072), a text editor opens as a tab
(`IPadTabHost` mounts `EditorWindow(document:embeddedInTab: true)`), and
`IOSEditorChrome`, which holds the toolbar Close button, is off for an
embedded editor. The tab is closed with the selected tab's `×`
(`ipad-tab-close`). The tests were stale; the app is right.

Fix, in the tests only:

- `UITestCase.closeEditor()` taps `ipad-tab-close` on iPad and
  `editor-close-button` on iPhone. All four call sites use it.
- The iPad-only file-stack test taps Save (`editor-save-button`) before
  going back to the notebook and checks the file on disk. The editor tab
  stays open with its edits, and closing it dirty asks Save / Don't Save, so
  the test saves explicitly.

What was verified: on m4mini (2026-12-04), `apple/scripts/run-uitests.sh all`
with this change passed the iPad and iPhone legs. That run also carried
temporary debug logging in app files, not part of this change. The macOS leg
didn't start there (the XCUITest runner timed out enabling automation mode),
so it says nothing about the Mac test.

`MacRemoteAndIntegrationUITests.testConnectedMachineNotebookAccessLinksAndDevicePrompts`,
listed in #1190, passed in the 2026-12-04 nightly (run 47299710653), so this
change leaves it alone.

Still failing, tracked separately: the iPad multi-tab Run test (#1215, an app
bug where Run in a tab can start no kernel) and the Mac kernel popover test
(#1190).
