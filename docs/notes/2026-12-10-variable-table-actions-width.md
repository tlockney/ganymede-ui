## 2026-12-10, Variables Table actions column fits Drill in (#1258)

The Variables dialog's Table uses `table-layout: fixed`, so the actions column took a fixed 124px from its header. With the fonts on GitHub's Linux runners, a row's **Copy** and **Drill in** buttons were wider than that: **Drill in** was cut off at the cell edge and a click on it landed on the cell.

`.variable-modal-col-actions` is now `calc(62px + 7.5em)`. The header cell that sets the width uses the buttons' 11px UI font, so the `em` part follows their text: 62px is the cell's padding plus both buttons' margins, padding and borders, and 7.5em leaves room for "Copy" and "Drill in" in wider fallback fonts (about 145px with Inter). The column can't size to its content under a fixed layout, and switching the table to `auto` would let long values widen the value column instead of ending in an ellipsis.

Tests: `e2e/variable-viewer.spec.ts` ("drills in past the first page") now checks that the row's Drill in button lies inside its actions cell and clicks it, instead of double-clicking the row. In this container (Inter) the old width also fit, so the check guards the runner fonts. The double-click path keeps a unit test in `VariableModal.test.tsx`: a double-click on an expandable row drills in, one in its actions cell does not.
