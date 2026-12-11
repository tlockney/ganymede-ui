## 2026-12-11, nightly WebKit e2e: Pyodide relay test and suite time limit (#1198)

The nightly WebKit e2e run had failed since 2026-12-01 on two counts.

**Pyodide relay test.** `e2e/kernel-relay.spec.ts` came in with the
in-app Pyodide kernel (#292, PR #1059, merged 2026-11-30 after that day's
nightly) and has never passed in WebKit. It checks in-place interrupt
through a `SharedArrayBuffer` and the `coincident` worker. Playwright's
WebKit reports `crossOriginIsolated` true on the isolated kernel page but
has no `SharedArrayBuffer` global (checked in the container with
Playwright 1.65.2's WebKit), so the kernel takes the non-isolated
`comlink` worker instead. Under the page's `require-corp` embedder policy
that worker closes before it posts anything (no `error` event), so the
first cell waits out its 120 s. With the isolation headers removed, the
same worker loads Pyodide and runs the cells, which points at the test
harness, not the app: the apps' kernel web view (WKWebView) has
`SharedArrayBuffer` and takes the `coincident` worker. The spec now joins
`WEBKIT_DESKTOP_IGNORE` with that reason; Chromium still runs it in PR CI.
A check through a real WKWebView is listed on #1202.

**Time limit.** The suite (200 tests on `webkit-desktop` and the touch
projects) passed the 20-minute `--global-timeout`, so later specs never
ran. Measured: in the 2026-12-10 nightly, the 147 tests that ran took
878 s on `macos-latest`, 1.31× the same tests in the container (672 s);
the 53 that didn't run take 256 s in the container, about 335 s on the
runner. Without the relay test's two 2.1-minute attempts, the whole suite
is about 18 minutes on the runner, too close to 20. The limit is now 30
minutes, and the job's `timeout-minutes` 40.
