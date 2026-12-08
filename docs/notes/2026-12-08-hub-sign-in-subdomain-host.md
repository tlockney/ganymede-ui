## 2026-12-08, JupyterHub sign-in docs: subdomain_host Hubs and timed-out tokens (#1285)

Follow-ups from the review of #1284 (JupyterHub sign-in, #1271), docs only.

- **Hubs with `subdomain_host`.** Such a Hub serves each user's server on its
  own host, while sign-in and the Token page stay on the Hub's host. The app
  looks for the Token page on the server URL's origin
  (`HubServer.isTokenPage` through `isOnHub`), so the sheet never sees it and
  stays on "Sign in; …" with no message and no timeout: the 30-second timer
  runs only while a token is being made. `docs/apps-machines.md` now says to
  paste a token on such a Hub. Failing with that text when a Hub page
  finishes loading on another host would need a Hub with `subdomain_host`
  to check against, and a Swift change; the docs answer is the one the issue
  allows, and it stays true if the sheet later says it too.
- **Timed-out sign-in.** Added to the list of cases where an unsaved token
  stays on the Hub: the request can still make a token after the 30-second
  timeout, and **Try Again** makes another.

The JupyterHub section's Unreleased note already covers the section, so no
new note. Nothing here changes code, so no tests.
