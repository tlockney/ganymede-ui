## 2026-12-07, automate two touch cell checks (#1202)

`e2e/compact-cells.spec.ts` gains two tests at its 390px touch viewport,
for #1202's "Playwright (WebKit): iPad and iPhone" lines:

- `the cell menu collapses and expands code by touch`: the cell's … menu
  has Collapse Code, which leaves the first line in a placeholder, then
  Expand Code, which brings the editor back.
- `running a cell from its menu leaves it the active cell`: with a cell
  below, Run from the first cell's … menu runs it and the first cell stays
  active, with no cell added.

The same line's log half (a long log opens at its tail; View full log and
Show last lines) was already covered by `a long log shows its tail, and
View full log opens it`. Four other lines in that section were already
covered by this spec and `cell-controls.spec.ts`, all passing in the
e2e-webkit run, and are ticked on #1202.

Mutation checked: a menu Run that moves to the next cell fails the second
test.
