## 2026-11-28, bleeding-edge release channel and hourly update checks (#966)

The Mac app now checks for updates every hour (`SUScheduledCheckInterval: 3600` in
`apple/project.yml`) instead of once a day, and Settings › General › Updates adds a
**Release channel** selector (**Releases** or **Bleeding edge**).

- **Feed signing on `main-build`**: `main-build.yml` already runs in the `release`
  environment (restricted to `refs/heads/main`) with the Developer ID certificate and
  notarization key. It now passes `SPARKLE_ED_PRIVATE_KEY` and `MAIN_COMMIT` to
  `apple/scripts/release-app.sh`, which derives `SUPublicEDKey` directly, embeds both
  `SUFeedURL` (releases) and `GanymedeMainFeedURL` (`releases/download/main-build/appcast.xml`),
  signs `Ganymede-macOS.zip`, and writes a signed `appcast.xml`. `publish` uploads the
  zip, then `SHA256SUMS-macOS`, then `appcast.xml` last so a check during upload cannot
  see the new feed ahead of the new zip.
- **Version ordering**: `main-build` keeps `<latest-release-run>.<main-build-run>`
  (`CFBundleVersion`, e.g. `45.123`). Sparkle's standard comparator balances dotted parts,
  so `45 < 45.123 < 45.124 < 46`: opting into **Bleeding edge** updates across main builds,
  and switching back to **Releases** stays on the current build until the next release
  replaces it without downgrading. Settings displays the build number on main builds
  (`UpdateVersion.display`).
- **Channel switching**: `UpdateChannel` defaults to `.releases` on every install
  (including manually downloaded main builds) and persists in `UserDefaults`.
  `AppUpdater` conforms to `SPUUpdaterDelegate` (`feedURLString(for:)`) to pick the
  active feed. Changing the channel drops an un-downloaded toolbar update from the old
  channel via a fresh controller, and otherwise calls
  `resetUpdateCycleAfterShortDelay()` so Sparkle sees the feed URL changed and checks
  the new channel in the background.

Unit tests in `UpdateFeedTests` and `UpdateCheckTests` cover feed validation, fallback,
channel persistence, version display, and channel-switch controller reset rules. Live
Sparkle updates across channels require a signed `main-build` run after merge.
