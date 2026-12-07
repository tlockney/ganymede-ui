## 2026-12-07, JupyterHub sign-in (#1271)

A remote whose URL is a JupyterHub single-user server
(`https://hub.example/user/<name>/`, under a prefix, or a named server
`.../user/<name>/<server>/`) gets a **Sign in with JupyterHub…** button in
Edit Remote. It opens the Hub's own sign-in in an in-app web view. Once the
person is signed in, the app asks the Hub for a new API token scoped to that
one server and puts it in the Token field; Save keeps it in the keychain as
for any token remote. No token copying.

**Why a minted token, not an OAuth session in the server.** A Hub OAuth
session would live in the Rust server, and kernels, terminals, the probe and
the mount would each need to learn it. A regular Hub API token makes the
remote an ordinary token remote, so all of those work unchanged and no
Ganymede (Rust) change is needed.

**Scope.** `access:servers!server=<urluser>/<servername>` (empty server name
for the default server): the token reaches that one server, not the user's
account. Verified against a real Hub: such a token gets 200 on
`/user/alice/api/status`, `/api/kernels`, `/api/kernelspecs` and 403 on the
Hub's token APIs. No `expires_in` is sent, so the Hub applies its own maximum
if it has one. The token's note is `Ganymede on <device name>`, to find and
revoke it on the Hub's Token page.

**Flow.** The web view loads `<prefix>hub/token`; signed out, the Hub
redirects to its login and back. When the main frame finishes loading exactly
that page (same scheme, host and port), `mintScript` runs there through
`callAsyncJavaScript` in `.defaultClient` (an isolated world), with `prefix`,
`note` and `scope` as arguments. It reads `_xsrf` (no header on an older Hub
without it), asks `hub/api/user` who is signed in (an admin may open another
user's server), and POSTs `hub/api/users/<name>/tokens`. The web view uses a
non-persistent data store, so no Hub cookie outlives the sheet; popups load in
the same view (OAuth providers open them). At most one mint per load; Cancel
during a mint drops the result (a token may remain on the Hub: revoke it
there).

**Validated** against JupyterHub 6.2.0 in a container (the protocol and the
scope checks above); also expected fine on 4.1+. A POST for the wrong user
answers 403 with a `message`.

**Not checked here.** No Swift toolchain in the container: the Swift is read,
not built. `HubServer.parse`, `isTokenPage`, `scope`, `note` and
`HubTokenResult.from` have tests in `HubSignInTests`; the web view flow is by
hand.

**By hand (#1205).**

- Mac: Edit a remote with a Hub URL, **Sign in with JupyterHub…** with a form
  login; the token fills in, the caption shows, **Check Server** runs; Save,
  then kernels and a terminal work. Cancel closes with no token. A wrong
  user's server URL shows the 403 message with Try Again. A non-Hub URL shows
  no button.
- iPad: the same, in the sheet; the keyboard and the Hub's page fit.
- A Hub that signs in through Google may refuse the in-app page: paste a token
  then (said in apps-machines.md).
