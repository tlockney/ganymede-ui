## 2026-12-08, Late Hub token after the timeout (#1290)

**Problem.** **Sign in with JupyterHub…** stops waiting for a token after
30 seconds (`HubSignInState.timedOut`), but the request in the web view can
still make one on the Hub. `mintFinished` dropped it, so it stayed on the
Hub's Token page as `Ganymede on …`, and **Try Again** made another.

**Change.** Both options of the issue, so that no late token is left while
the sheet is open. `mintFinished` now returns a `MintOutcome`:

- the mint in flight: as before, `.use(token)` closes the sheet, a failure
  shows its text;
- the mint that timed out, with no Try Again since: its token is used
  (`.use`), since the timeout was only the app giving up waiting; its
  failure is ignored and the timeout text stays;
- a mint a Try Again replaced (`retry()` records the generation it
  replaced, `supersededThrough`, so this holds before the new mint starts
  too, and for a Try Again while a mint is in flight): a token with an id
  and user is `.discard`ed, and `HubSignInController` runs the new
  `HubServer.deleteScript` (`DELETE hub/api/users/<user>/tokens/<id>`, same
  `X-XSRFToken` header as the mint) in the same web view. The newer mint and
  the sheet's phase are not touched. A failed delete is logged with
  `NSLog` and not shown; the token then stays on the Hub;
- after Cancel, the sheet going away, or a token already handed over: `.none`.
  The web view may be gone, so nothing is deleted, and the docs still list
  such a token among those to revoke by hand.

`mintScript` returns the token's `id` (only when it is a non-empty string)
and the `user` it was made for, and `HubTokenResult.token` carries both
(`id:` and `user:`, nil by default) so the sheet can delete the token.

**Left as is.** A Try Again loads the token page again, so the old page's
script may be torn down and its request then fails in the web view instead
of finishing; its token, if the Hub made one, stays and isn't deleted here
(no id is known). Nothing was changed for that.

**Tests.** `HubSignInTests`: one test per case of the state table (in
flight, timed out then token or failure, Try Again before or after the new
mint starts, no id or user, cancelled, closed after a token), `from` reading
`id` and `user`, and the scripts run in JavaScriptCore against the stub
`fetch` (`mintScript` returns `id` and `user`; `deleteScript` url, header,
encoding, error answer and throw). Swift can't build in the container this
was written in, so the Mac CI run is the first build.

The JupyterHub section's Unreleased note already covers all of this, so no
new note.
