## 2026-12-19, Expanded view opens a chart (#1399)

The expanded view took only `source` and `table` targets, so a Vega or
Vega-Lite output (#1386) could only be read at the width of the prose
column. A third target, `chart`, renders the output's spec through the
rendermime registry's own Vega renderer, at the dialog's size.

- `chartTargetFromOutput` (`src/lib/expanded-view.ts`) takes the output's
  whole bundle, so the kernel's `image/svg+xml` fallback still shows for an
  untrusted spec that loads data. The title is `Chart`, or `Chart · <title>`
  from the spec's `title` or `title.text`; it reads the spec with
  vega-output's `parseSpec`.
- The notebook's output bar (`output-labels.ts`) and the journal's output
  row get an **Expand chart** button on a chart that has no other bar. The
  notebook's `onExpandTable` callback became `onExpandOutput`, with a
  `kind` of `table` or `chart`.
- The chart is drawn as an `<img>` of the SVG, so CSS scales it to the
  host's width, keeps its aspect ratio and caps its height to the dialog.
