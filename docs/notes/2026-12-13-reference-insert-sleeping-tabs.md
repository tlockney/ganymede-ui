## 2026-12-13, Reference Insert into a sleeping iPad tab (#1211)

A slice of #1211. The iPad keeps a few notebook tabs' web views live
(`maxLiveWebViews`) and puts the others to sleep: `hibernate()` releases the
web view and calls `page.forgetPage()`, which resets the tab's page state.
Insert's target was the most recently focused tab whose live state
`takesReferenceExample`, so a sleeping tab was never a target: after a
memory warning, or with the reference tab selected at launch, Insert was
disabled or went to an older live notebook instead of the one used last.

### What changed

- `IPadPageTabState.takesReferenceExample` is the target test now: a live
  tab asks its page state, as before; a sleeping tab counts when its target
  is a notebook and its remembered kernel language (`cachedLanguage`, kept
  across hibernation and restore) is TypeScript
  (`PageState.isReferenceExampleLanguage`). `referenceInsertTarget()` picks
  the most recently focused of these.
- The order of a sleeping tab's insert. Insert queues `insert-snippet` on
  the target's page and then selects its tab, which wakes it.
  `PageModel.run` waits only for the page to be `ready`, which means
  connected to a backend: a waking tab is connected before its notebook has
  loaded, and the page's `insert-snippet` refuses with no notebook. The
  reference now uses `PageModel.runWhenNotebookOpens`, which runs at once
  when the page shows a notebook and otherwise holds the command until a
  state with a notebook arrives. `forgetPage()` drops what it holds.
- A woken page posts its first ready state with `path` already set while
  the notebook is still opening, so `hasNotebook` alone flushed the insert
  too early and the page refused it (the UI Tests failure). The page state
  carries `notebookOpen` now, and `PageState.notebookTakesEdits` (open and
  its cells editable, so not while its room reconnects) is what
  `runWhenNotebookOpens` waits for.
- `--uitest-max-live-webviews N` lets a UI test put a tab to sleep by
  opening one more.

### Tests

- `PageModelTests`: a notebook command waits past `ready` until a notebook
  opens, runs at once when one is open, and is dropped by `forgetPage()`.
- `IPadTabStoreTests.testReferenceInsertTargetCountsSleepingTypeScriptNotebooks`:
  a sleeping TypeScript notebook focused last is the target over an older
  live one; a sleeping Python notebook or a sleeping tab without a notebook
  is not.
- `APIReferenceTests.testConfiguredInsertRunsInsertSnippetOnTheTargetsPage`
  now gives its page an open notebook.
- `UITestHarnessTests` covers the new argument.
- `IOSReferenceTabUITests.testIPadInsertWakesASleepingNotebookAndLandsOnceItOpens`
  (iPad, run by the UI Tests workflow): with one live web view, a CSV tab
  puts the notebook to sleep, the reference's Insert wakes it, and the
  example's code shows in the notebook after its own text.
- `IOSReferenceTabUITests.testIPadWokenNotebookReconnectsAndTakesEdits`
  (iPad): a notebook woken from sleep shows no "Reconnecting" banner after
  40 seconds and takes a new code cell.
- `PageStateTests.testANotebookTakesEditsOnceItHasOpenedAndIsEditable`, and
  `PageModelTests` holds a command while the notebook opens and while its
  room reconnects.
