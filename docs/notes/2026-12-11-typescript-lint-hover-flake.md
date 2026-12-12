## 2026-12-11, TypeScript lint hover found a half-typed line's error (#1320)

The nightly WebKit run at 943d343 failed `webkit-typescript.spec.ts`: the
offline check typed `const offMoon: string = offN;` key by key, a lint pass
ran over the half-typed line and marked `cons` (TS2304), and the test's
`.cm-lintRange-error` locator found that stale mark, so the hover showed
"Cannot find name 'cons'" instead of TS2322. Both TypeScript specs now insert
the line whole with `insertText` and wait for the mark over the declared name
(`badMoon`, `offMoon`, `s`), where TS2322 lies.
