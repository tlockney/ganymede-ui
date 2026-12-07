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
- **Other users of the secret.** `AppModel.bearerToken(for:)` is the
  secret for a token remote and empty for a password one. The kernel gateway
  config, `server(of:)` (terminals, the row) and the this-Mac check use it,
  so a password is never sent as a token. Consequence: a password remote
  can't run kernels (the toggle is hidden for it and `save()` refuses it)
  and its URL doesn't open terminals (SSH terminals are unaffected). Moving
  kernels to such a remote would need the gateway to sign in too.
- **Editor.** A "Sign in with" segmented picker (Token, Password) above the
  secure field for a URL remote not over an SSH tunnel; the label and the
  footer follow it. Switching kind shows the saved secret only when the
  kind is the saved one, else empties the field (a token isn't the
  password). The saved form of the kind is nil for a token.
- **Probe.** A direct probe can't sign in, so a password remote is probed
  through the app's own mount (`/machines/{id}/`) and, with no local server
  yet, not at all (capabilities unknown). The mount is the same one the ATS
  fallback uses; it is the target's endpoint here, with no direct attempt.
  Because the mount endpoint doesn't name the remote's URL or kind,
  `RemoteProbeTarget.key` (endpoint, kind, URL) is what the cache compares,
  not the endpoint alone. The editor can check a password remote only as
  saved (URL, kind and password equal the saved ones), and says so.
  `RemoteProbeTarget.target(for:direct:mount:)` holds the choice so a test
  can reach it.

### Left

- Docs say JupyterHub works with `/user/<name>/` and an API token (it is a
  token remote); Hub OAuth sign-in isn't supported.
- Kernels and terminals on a password remote (above).
- By hand on a Mac, against a stock `jupyter_server` with a password: add,
  wrong password (502 shown as a connection error), kind switch remounts.
