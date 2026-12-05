## 2026-12-05, minimatch 11.0.10 for GHSA-3924-r96c-gp9w (#1244)

The Dependabot sweep refreshed minimatch 11.0.9 -> 11.0.10 in `package-lock.json` for GHSA-3924-r96c-gp9w (low): a `__proto__` key in the options passed to `minimatch()` could poison its shared matcher cache. The three copies are dev only, under eslint, @eslint/config-array and @typescript-eslint/typescript-estree, which ask for `^11.0.5` and `^11.0.1`, so `npm update minimatch` fixed them with no `package.json` change.

The other new alert, glob GHSA-c6wh-w8c3-cv3g (medium, an absolute `ignore` pattern skipped when the root path contains braces), stays open: glob 11.1.0 comes from workbox-build 7.4.1 (via vite-plugin-pwa), which asks for `^11.0.1`, and only glob 14.0.6 has the fix. workbox-build runs at build time over this repo's own `dist`, whose path has no braces, so it is not reachable. It waits with the earlier vite-plugin-pwa minimatch alerts for a workbox-build release on a fixed glob.
