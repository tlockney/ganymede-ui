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
if it has one. The token's note is `Ganymede on <device name>` (the Mac's computer name
from `SCDynamicStoreCopyComputerName`, not `Host.current()`, which can block
on name resolution; "iPad" or "iPhone" on iOS, which gives no user-assigned
name without an entitlement), to find and revoke it on the Hub's Token page.
A Hub before JupyterHub 2 ignores `scopes` and makes a full-account token:
the script sees that the answer doesn't list the scope, deletes the token and
says so, and the person pastes a token instead.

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

**Validated.** The mint script was run against a real JupyterHub 6.2.0 in a
headless Chromium: form login, scope `access:servers!server=<user>/`; the
token reaches `/user/<name>/api/status` and `/api/kernels`, and a scope for
another user's server is refused with 400. A POST for the wrong user answers
403 with a `message`. Also expected fine on 4.1+. WebKit runs the script only
in the by-hand check below. A Hub that signs in through Google may refuse the
embedded page; follow-up in #GOOGLE.

**Timeout.** A mint that hasn't finished 30 seconds after it starts fails with
"The Hub didn't answer. Try Again, or paste a token."; a late answer of that
mint is dropped.

**Tests.** No Swift toolchain in the container: the Swift is read, not built.
The decisions (which page starts a mint, late results, retry, timeout) are in
the pure `HubSignInState`, and `HubServer.parse`, `isTokenPage`, `scope`,
`note`, `signInTarget`, the caption predicate and `HubTokenResult.from` are
pure too: all have tests in `HubSignInTests`. The web view is plumbing only,
checked by hand.

**By hand (#1205).**

- Mac: Edit a remote with a Hub URL, **Sign in with JupyterHub…** with a form
  login; the token fills in, the caption shows, **Check Server** runs; Save,
  then kernels and a terminal work. Cancel closes with no token. A wrong
  user's server URL shows the Hub's refusal (403, or "The Hub answered 400:
  ...") with Try Again. The token's note on the Hub's Token page reads
  `Ganymede on <computer name>`. A non-Hub URL shows
  no button.
- iPad: the same, in the sheet; the keyboard and the Hub's page fit. The note
  reads `Ganymede on iPad`.
- A Hub that signs in through Google may refuse the in-app page: paste a token
  then (said in apps-machines.md).
