## 2026-12-20, UI Tests: one job per platform (#1519)

The nightly UI Tests run (platform `all`) ran macOS, iPad and iPhone one
after another in one job and hit the job's 90-minute timeout on 12-18 and
12-19, so it was cancelled with no result. A macOS-only run takes about 75
minutes and an iPad-only one about 50 to 65.

- `ui-tests.yml` now runs a matrix over the platforms: `all` (and the
  schedule) gives `macos`, `ipad` and `iphone`; `ios` gives `ipad` and
  `iphone`; a single platform gives one job. `fail-fast: false`, so one
  platform's failure doesn't cancel the others.
- Timeouts per job: 120 minutes for macOS (its run is close to 90 on its
  own), 90 for each Simulator.
- Mac-only steps (Automation Mode, the stock `jupyter_server`, the menu bar
  helper bundle-swap check, the bundled CLI's MCP check) run in the `macos`
  job only, keyed on `matrix.platform`.
- Artifacts carry the platform (`ui-test-results-<platform>`,
  `app-screenshots-<platform>`): parallel jobs can't upload to one name.
- The check on a dispatched head is now `ui-tests (<platform>)`.
- `run-uitests.sh` and `capture-screenshots.sh` already took a single
  platform, so they are unchanged.
