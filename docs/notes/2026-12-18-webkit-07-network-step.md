## 2026-12-18, WebKit e2e: 07 UI Frameworks proven, network on its own step (#1432)

Follow-ups from the round-3 review of #1422.

- **07 UI Frameworks passes in WebKit.** Proof run
  [49680037587](https://github.com/tlockney/ganymede-ui/actions/runs/49680037587)
  (examples.spec.ts only) and the nightly
  [50019163116](https://github.com/tlockney/ganymede-ui/actions/runs/50019163116)
  on 2026-12-17 both pass it in `webkit-desktop` (5.7 s and 6.8 s). #1201's
  Examples line notes the web half.
- **Only 07 sets `E2E_NETWORK`.** `e2e-webkit.yml` set it on the whole suite
  step, and PRs dispatch the same workflow as WebKit proof for their own
  specs, so an esm.sh outage failed those runs too. The suite step now runs
  offline with `--grep-invert "07 UI Frameworks"`, and a second step runs
  only 07 (`-g`) with the flag. The second step runs whenever the suite step
  ran, pass or fail, and writes to `test-results-network` with the list
  reporter, so it doesn't wipe the suite's failure artifacts or HTML report;
  the upload takes both folders.
