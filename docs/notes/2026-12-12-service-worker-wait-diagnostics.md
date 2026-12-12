## 2026-12-12, WebKit e2e: say why the service worker never came (#1331)

Three WebKit first tries waited for Workbox's service worker until they
timed out: `served.spec.ts:47` polled 60s for a controller, and
`pyodide-kernel.spec.ts:29` sat 4 minutes in `navigator.serviceWorker.ready`.
Both passed on retry, and the traces couldn't be read, so nothing says
whether the install failed on a precache fetch, stalled, or never started.

The specs that wait for the worker now call `waitForServiceWorker` in
`e2e/helpers.ts`: it polls for an activated worker (and, by default, a
controller) and, when it times out, fails with each registration's
`installing`, `waiting` and `active` states. A bare `ready` in a long
test no longer spends the whole test timeout either: the wait ends at
60s with that state in the error. The next failure's log should say which
of the three it is.
