## 2026-12-12, Reference Insert: one undo step, a visible disabled reason (#1211)

The first slice of #1211, the web side. The native items (Insert from the
Mac reference window, the iPhone and a second iPad scene, hibernated iPad
tabs, and feedback when an insert is refused) are still open on #1211.

### One undo step

`insert('code', source)` used `NotebookActions.insertBelow`, which inserts
an empty cell, and then set the source. The notebooks are built with
`disableDocumentWideUndoRedo: true`, so the insert went to the notebook's
undo history and the source to the new cell's own: ⌘Z while editing the
inserted cell left it empty. The source now goes in with the cell
(`sharedModel.insertCell` with `source`), as `insertBelow` would place it:
below the active cell, active, selection cleared, command mode. One undo in
the notebook removes the cell, and the cell's own history starts empty.
Inserting an empty cell (Insert Code or Markdown Cell) still goes through
`insertBelow` and edit mode.

A first test, one notebook undo after the insert, passed before the change:
Yjs groups the two edits within its capture window, so the notebook history
was already one step. The test that fails without the change checks the
cell's own history (`canUndo()`).

### The disabled reason on touch

A disabled Insert button said why only in its `title`, which touch can't
show. Each Insert button now has a `.ref-example-hint` line, "Open a
TypeScript notebook to insert", beside it while it is disabled. It is
hidden on pointer devices (`@media (hover: hover)`), which keep the
tooltip, and the button names it with `aria-describedby` while disabled, so
screen readers hear the reason too.

### Tests

- `NotebookPane.test.tsx`: `undoes an inserted snippet in one step (#1211)`
  fails without the change (`canUndo()` was true).
- `reference.test.ts`: `shows why Insert is disabled as text a touch user
can see (#1211)` covers the line, its `hidden` state and
  `aria-describedby` across enable and disable.
