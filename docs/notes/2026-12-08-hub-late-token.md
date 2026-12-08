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
- a mint a Try Again replaced (`retry()` and a `pageFinished` that
  starts a mint record the generation they replace, `supersededThrough`, so
  this holds before the new mint starts too, for a Try Again while a mint is
  in flight, and when the token page loads again by itself after a timeout:
  a refresh, the Hub's Token link): a token with an id
  and user is `.discard`ed, and `HubSignInController` runs the new
  `HubServer.deleteScript` (`DELETE hub/api/users/<user>/tokens/<id>`, same
  `X-XSRFToken` header as the mint) in the same web view. The newer mint and
  the sheet's phase are not touched. The delete runs only when the page
  showing is on the Hub (`isOnHub`), else it is skipped and logged. A 404
  means the token is already gone (a newer mint's sweep took it): done. Any
  other failure is logged with `NSLog` and not shown; the token then stays on
  the Hub;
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
(`HubSignInController.makeTag()`, 12 hex characters, 48 bits) and every mint
of it uses the note `Ganymede on <device> (<tag>)`
(`HubSignInController.mintNote`, `HubServer.note(deviceName:tag:)`). Two
sweeps delete tokens by that note, both from one JavaScript function
(`HubServer.sweepFunctionSource`, put at the start of `mintScript` and
`sweepScript`, so they can't drift): the Hub's list of the user's
`api_tokens` is read and each entry with exactly that note and a non-empty
string `id` (other than the new token's, for the mint) is deleted; entries
that aren't objects, or whose `id` is a number, `null` or empty, are never
touched. A 404 on a delete counts as gone, not failed. Another sheet, another
device or a token made by hand has another note and is never touched.

- After `mintScript` makes a token that lists the scope: the sweep runs
  inside the mint and deletes the sheet's other tokens. It is best effort: a
  failed list, an answer of another shape or a failed delete leaves the new
  token as the result (`sweepFailed` is logged by the controller). The
  old-Hub take-back doesn't sweep, and neither does a mint whose answer has no
  id (it couldn't tell the new token from the old ones).
- On Cancel (`HubSignInController.cancel()`): if the sheet was not already
  closed (a token handed over was swept by its mint), at least one mint
  started, and the web view's page is on the Hub, `HubServer.sweepScript` asks
  `hub/api/user` who is signed in and deletes every token with the sheet's note.
  Fire and forget: the sheet doesn't wait, and a failure is logged with
  `NSLog`. The task holds the web view until the script ends, and
  `stopLoading()` runs after it, not before: it should only stop navigation,
  but nothing documents that it leaves a running `callAsyncJavaScript` alone, so
  nothing depends on that. The sheet going away (`onDisappear`) may tear the
  web view down before the script ends: best effort. A second `cancel()` call
  while the sweep runs doesn't stop loading under it.

**Still left.** What the sweeps can't see or reach stays on the Token page with
the sheet's note, and the docs list it among the tokens to revoke by hand:
a token the Hub finishes making after the sheet is closed or cancelled or
after the last sweep (the Hub's list doesn't show it yet, or the sheet is
gone); a sheet cancelled while it shows a page that isn't the Hub's (no sweep
runs there); a sheet that goes away before its sweep finishes. The note's tag
tells the sheet's tokens apart.

**Tests.** `HubSignInTests`: one test per case of the state table (in
flight, timed out then token or failure, Try Again before or after the new
mint starts, the token page loading again after a timeout without a Try Again,
no id or user, cancelled, closed after a token), `from` reading `id` and
`user`, the note and tag formats, `HubSignInController.mintNote` (same on two
reads, `Ganymede on <device> (<12 hex>)`, different between controllers;
creating the controller loads nothing), the mint's sweep (exact note and
another id only, numeric, empty and `null` ids and non-entries never deleted,
list or delete failures, a 404 not a failure, wrong shapes, no list on the
take-back path), `sweepScript` (same note only, same guards, user or list
failures return without throwing, prefix and encoding), and the scripts run in
JavaScriptCore against the stub `fetch` (`mintScript` returns `id` and `user`;
`deleteScript` url, header, encoding, error answer and throw). The controller's
`.discard` to delete and Cancel to sweep wiring is not tested: it needs a seam
around the web view (ganymede-ui automation issue). `HubSignInView.swift` is
now in the `GanymedeTests` sources in `apple/project.yml`, which the tag test
needs. Swift can't build in the container this was written in, so the Mac CI
run is the first build.

The JupyterHub section's Unreleased note already covers all of this, so no
new note.
