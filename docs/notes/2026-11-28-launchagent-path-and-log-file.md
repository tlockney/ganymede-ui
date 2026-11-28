## 2026-11-28, LaunchAgent login-shell PATH and log file flags (#963)

`GANYMEDE_REF` now includes both `tlockney/ganymede#999`
(`--path-from-login-shell`) and `tlockney/ganymede#1003` (`--log-file` with
`~/` expansion and `0700`/`0600` permissions), so the Mac app's bundled
LaunchAgent plist no longer needs to defer either flag.

- Updated `apple/LaunchAgents/com.ganymede-server.Ganymede.server.plist` so
  `ProgramArguments` runs `ganymede serve --no-browser --port 0
--path-from-login-shell --log-file ~/Library/Logs/Ganymede/server.log` and
  removed the deferred-flag comments from #912.
- Kept `StandardOutPath` and `StandardErrorPath` out of the plist because
  `launchd` does not expand `~/` in static signed bundle plists; delegating
  log creation to `ganymede serve --log-file` gives every user the right
  home-relative path with private permissions.
- Extended `apple/scripts/check-app-bundle.sh` and
  `BackgroundServerTests.testLaunchAgentPlistHasExpectedKeysAndNoToken` to
  assert both flags are present in the bundled plist, and updated
  `docs/apps.md` under `### Background server`.
