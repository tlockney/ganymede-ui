## 2026-12-09, A jupyter.table value opens in the Variables viewer's Table view (#1252)

A cdp-kernel `jupyter.table(...)` value opened in the expanded Variables
viewer in Raw, with Table enabled but not chosen. The viewer picks its first
view before the rich bundle arrives, and `defaultModalView` picks Table only
for tabular types and expandable tabular collections. A `jupyter.table` value
is an `Object` with `variablesReference` 0, so it got Raw, even though its
bundle carries a DataResource table (#1202 expects those in Table).

`useVariableModal` now revisits the choice when the bundle arrives. In
`loadRich`, if the bundle has a table, the view is Raw, the target is not
expandable and the person has not picked a view in this navigation session,
the view becomes Table. A view counts as picked when the person presses a view
button, or when a breadcrumb restores a saved view. A fresh open, and a
drill-in, clear it. The stale-session guards run first, so a bundle that
arrives after the person moved on changes nothing.

Refresh no longer forces a non-expandable, non-tabular value to Raw when the
view is Table. It keeps Table and `loadRich` falls back to Raw if the new
bundle has no table. A refresh does not count as a pick, so a Raw view that
the app chose returns to Table when the table comes back. While the bundle
reloads the Table pane for such a value reads "Reading <name>…" instead of "No
entries".

Tests: `src/lib/useVariableModal.test.ts` covers a table bundle switching to
Table, an HTML/text/PNG bundle staying in Raw, a person's pick before the
bundle arrives, a stale bundle after opening another variable, a breadcrumb
restoring Raw, and refresh in Table. `src/components/VariableModal.test.tsx`
covers the open in Table and the loading state on refresh. The e2e test
"shows cdp-kernel's rich values in Table and Raw" now expects Table to be
pressed when the dialog opens.
