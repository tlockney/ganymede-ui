## 2026-12-15, run chosen UI tests on CI (#1382)

Why: to reproduce an iPad or iPhone UI test failure on CI, threads pushed a
temporary commit that added `-only-testing` and `-test-iterations` to
`run_sim`, then had to drop it before opening the PR.

- `ui-tests.yml` takes `only_testing` and `iterations` dispatch inputs and
  passes them to `run-uitests.sh` as `UITEST_ONLY` and `UITEST_ITERATIONS`
  through the step's env, never inlined into the shell.
- The script checks both against a pattern (identifiers, `/`, commas;
  1-99) and adds the target name for the platform, so the same class list
  works for `ipad` and `iphone`.
- Empty array expansions use `${a[@]+"${a[@]}"}` so the script also runs
  under bash 3.2 with `set -u`.
- Nightly runs pass neither and run as before.
