## 2026-12-12, WebKit e2e: say why the service worker never came (#1331)

Three WebKit first tries waited for Workbox's service worker until they
timed out: `served.spec.ts:47` polled 60s for a controller, and
`pyodide-kernel.spec.ts:29` sat 4 minutes in `navigator.serviceWorker.ready`.
Both passed on retry, and the traces couldn't be read, so nothing says
whether the install failed on a precache fetch, stalled, or never started.

The specs that wait for the worker now call `waitForServiceWorker` in
`e2e/helpers.ts`, which polls for an activated worker (and, by default, a
controller) and fails at 60s rather than spending the whole test timeout.
Its error has each registration's `installing`, `waiting` and `active`
states. Those alone can't tell a failed first install from one that never
started: with no older worker, a failed install drops the registration,
so both show none. So `watchServiceWorker`, called before the page loads,
also records each `register` call and its outcome, each worker's state
changes (a failed install ends `redundant`), `controllerchange`, and
same-origin requests that fail or answer 400 or more, and the error
carries those too. `service-worker-wait.spec.ts` checks the error with
service workers blocked. Once #1321 merged, `webkit-typescript.spec.ts`'s
controller wait moved to the helper as well.
