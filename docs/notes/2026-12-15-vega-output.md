## 2026-12-15, Vega and Vega-Lite outputs (#1386)

Charts from altair or any kernel that emits `application/vnd.vegalite.v5+json`,
`.v6+json`, `application/vnd.vega.v5+json` or `.v6+json` now draw in the
notebook, the journal and the expanded view (they share the base rendermime
in `src/lib/jupyterlab.ts`).

- `src/lib/vega-output.ts` compiles the spec with the app's vega 6.4.0 and
  vega-lite 6.5.0, draws it to an SVG string and shows that through the
  existing `ImageSVG` renderer (an `<img>`, so no script runs and it follows
  the theme's text color). The chart config uses `currentColor` and a
  transparent background; a spec's own `config` wins.
- Not `@jupyterlab/vega5-extension` (4.7.0): it pins vega 5, vega-lite 5 and
  vega-embed, a second copy of both libraries next to the vega 6 that
  `jupyter.chart` already ships. There is no vega6 extension on npm. No new
  dependency: vega and vega-lite were already in `package.json`.
- Both load on the first chart (`import()`), no CDN. Build size: main chunk
  1,581,192 to 1,583,734 bytes; a new lazy chunk of 508 kB (179 kB gzip) for
  vega; `dist` total 60.74 MB to 61.50 MB.
- An untrusted output may not fetch `data.url`: the loader rejects. Vega
  swallows the failure into an empty dataset, so the test checks no `fetch`.
- Test: `src/lib/vega-output.test.ts` (vitest + jsdom) draws an altair-shaped
  v5 bundle, a Vega spec, a bad spec, and the trust rule.
