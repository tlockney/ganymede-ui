## 2026-12-16, Expand all survives a refresh (#1431)

The e2e test 'Expand all opens rows three levels down' failed now and then:
`a` or `b` was open but had no children, so `c` never showed.

- Cause: `load()` runs on every kernel idle. A refresh that committed during
  an Expand All walk bumped `committedSnapRef` and stopped the run. The
  commit's own fill had run before `nest` and `a` were in `expandedRef`, so it
  had no children for them. `rerequestPages` refilled only the expanded nodes
  it saw without children at the top (`nest`), not the levels below that load
  later, and nothing was left to walk them.
- Fix (`src/lib/useVariables.ts`): the walk is `runExpandAll(start)`.
  `load()` reads `expandingAllRef` before it stops the run and, after
  `rerequestPages`, starts a new run on the committed tree through
  `expandAllRef`. The old run's late replies are still dropped (old
  snapshot); nodes that already have children cost no fetch. Everything else
  that stops a run still does: a new press, Collapse All, a kernel, focus or
  query change, hiding the panel, and an error, unsupported or no-kernel
  commit. A resume needs a commit, which needs a kernel idle, so it cannot
  loop.
- Tests: 'stale runs (row 6)' replaces "a refresh mid-run stops the walk"
  with one that checks the resumed walk and the dropped late reply (it also
  covers a commit that lacks children for an expanded node). Added: an error
  commit mid-run does not resume, and an idle refresh with no run starts
  none.
- Expand All is unreleased, so the docs carry no new note.
