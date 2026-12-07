## 2026-12-07, Password sign-in for standard Jupyter machines (#706)

A connected machine that runs a standard `jupyter_server` with a password
(no token) couldn't be added: the apps only sent `Authorization: token`.
ganymede#1099 (`9b649510`, not released yet) added
`ganymede_server_add_machine_password`: the embedded server logs in at the
machine's login page, keeps the session in memory, and never gives the
password to the page. This is the apps' half. The rest of #706 (capability
probe, badges, Journals, kernel usage) had shipped.

### What was built

- **Pin.** `GANYMEDE_REF` in `ci.yml` moves from `v0.20.0` to the commit,
  so macos-app, ios-app and ui-tests build the XCFramework and CLI from
  source. `release-pins.sh` moves it back to the tag once Ganymede
  releases. Nothing else pins Ganymede (`GANYMEDE_VERSION` is the e2e CLI;
  `UPSTREAM.json` is untouched).
- **Model.** `Remote.signIn: SignIn?` (`token` or `password`), nil for a
  token so a remote saved by an older build decodes unchanged and a token
  remote encodes as before. The secret stays in the remote's keychain item;
  the kind says what it is. `Remote.usesPassword` is the kind plus a URL and
  no SSH tunnel: a tunnel's token is read over SSH, so a kind saved on a
  remote later given a tunnel does nothing.
- **Mount.** `ServerHost.addMachine(id:url:password:)` beside the token one,
  with the same error handling. `syncMachines` mounts a password remote with
  a non-empty secret that way, else as before. The `mounted[id]` key is now
  `MachineMounts.key`: `url|secret` as it was, and `password|url|secret` for
  a password mount, so changing only the kind remounts. It still holds the
  raw secret, as it did the token (memory only); a hash would have changed
  every existing key and its tests for no gain.
- **Other users of the secret.** `Remote.bearerToken(for:secret:)` is the
  secret for a token remote and empty for a password one. The kernel gateway
  config (both platforms) and the this-Mac check read it, so a password is
  never sent as a token. A password remote can't run kernels, as the
  gateway signs in by token: `Remote.canRunKernels` (a server, no password)
  gates the picker in Settings, `kernelRemote`, `useForKernels`,
  `requestUseForKernels`, the saved choice on load, and the editor's toggle,
  and saving a remote the kernels ran on as a password one moves them to
  this device.
- **Terminals.** `Remote.serverEndpoint(for:secret:tunnel:mount:)` is the
  server a terminal or probe reaches: a tunnel's endpoint, the app's own
  mount for a password remote (nil until the machine is mounted), else the
  URL with its token. `AppModel.server(of:)` calls it, so a "(Server)"
  terminal on a password machine goes through the mount, which signs in and
  forwards `api/terminals` and `terminals/websocket` (ganymede#1099 opens a
  terminal through a password mount in its test). Until it is mounted the
  window says "Not connected to <machine> yet." and opens when the mount
  is made (`AppModel.mountChanges`).
- **Editor.** A "Sign in with" segmented picker (Token, Password) above the
  secure field for a URL remote not over an SSH tunnel; the label, the
  footer and the kernels toggle follow it, so a remote switched to an SSH
  tunnel says "Token" again. Switching kind shows what was typed under that
  kind in this edit, else the saved secret when the kind is the saved one,
  else an empty field (a token isn't the password). The saved form of the
  kind is nil for a token. Removing a password remote says its password is
  removed.
- **Probe.** A direct probe can't sign in, so a password remote is probed
  through the app's own mount (`/machines/{id}/`) and, with no mount yet,
  not at all (capabilities unknown). The mount is the same one the ATS
  fallback uses; it is the target's endpoint here, with no direct attempt.
  Because the mount endpoint doesn't name the remote's URL, kind or
  password, `RemoteProbeTarget.key` (endpoint, kind, URL and a digest of
  the password: the first 16 hex digits of its SHA-256, never the password)
  is what the cache compares, not the endpoint alone, so changing the
  password drops a cached result. The editor can check a password remote only as
  saved (URL, kind and password equal the saved ones), and says so.
  `RemoteProbeTarget.target(for:direct:mount:)` holds the choice so a test
  can reach it.

### Left

- Docs say JupyterHub works with `/user/<name>/` and an API token (it is a
  token remote); Hub OAuth sign-in isn't supported.
- By-hand checks on ui#1205, on a Mac against a stock `jupyter_server` with
  a password: add, wrong password (502 shown as a connection error), kind
  switch remounts, a terminal through the mount.
- Follow-ups: JupyterHub OAuth sign-in and kernels on a password machine
  (issues to be filed).
