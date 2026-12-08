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

**Sweep.** A Try Again loads the token page again, and WebKit ends a pending
`callAsyncJavaScript` when its page goes away, so the replaced mint's result
usually arrives as an error, not a token, even if the Hub made one. The
`.discard` path above then rarely runs. So each sheet has a tag
(`HubSignInController.makeTag()`, 6 hex characters) and every mint of it uses
the note `Ganymede on <device> (<tag>)` (`HubServer.note(deviceName:tag:)`).
After `mintScript` makes a token that lists the scope, it lists the user's
`api_tokens` and deletes each with exactly that note and another id. Another
sheet, another device or a token made by hand has another note and is never
touched. The sweep is best effort: a failed list, an answer of another shape
or a failed delete leaves the new token as the result (`sweepFailed` is
logged by the controller). The old-Hub take-back doesn't sweep, and neither
does a mint whose answer has no id (it couldn't tell the new token from the
old ones).

**Still left.** A token made after the sheet closed (Cancel, the sheet gone,
a token already handed over), and the tokens of a sheet whose later tries all
fail and that is then cancelled: no later mint sweeps them. The docs list
them among the tokens to revoke by hand, with the note's tag to tell the
sheet's tokens apart.

**Tests.** `HubSignInTests`: one test per case of the state table (in
flight, timed out then token or failure, Try Again before or after the new
mint starts, no id or user, cancelled, closed after a token), `from` reading
`id` and `user`, the note and tag formats, the sweep (exact note and another id
only, list or delete failures, wrong shapes, no list on the take-back path), and the scripts run in JavaScriptCore against the stub
`fetch` (`mintScript` returns `id` and `user`; `deleteScript` url, header,
encoding, error answer and throw). Swift can't build in the container this
was written in, so the Mac CI run is the first build.

The JupyterHub section's Unreleased note already covers all of this, so no
new note.
