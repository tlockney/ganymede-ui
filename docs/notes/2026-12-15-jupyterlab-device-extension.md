## 2026-12-15, JupyterLab extension for `device` (#1221)

The last Phase R leftover: JupyterLab now answers a cdp-kernel cell's
`connectDevice(jupyter.comm)` the way the notebook page does in a
browser, through an extension in `packages/jupyterlab-device`. It is off
by default in every sense: a package of its own that nothing in the app
or its build uses.

Design calls:

- **Build without Python.** JupyterLab 4.6 moved its extension builder
  out of `@jupyterlab/builder` (which stops at 4.5) into
  `@jupyter/builder` (rspack), which reads JupyterLab's core metadata
  from `@jupyterlab/core-meta`. `npm run build` runs its
  `build-labextension` against core-meta 4.6.6, so the build needs Node
  only, like the rest of the repo. The output is a prebuilt (federated)
  extension in `labextension/`; JupyterLab's packages are shared from
  the page, so the bundle holds only this code and the device package
  (about 60 KB).
- **Not an npm workspace.** The root's workspaces are now
  `packages/agent` and `packages/device` instead of `packages/*`, so the
  builder and JupyterLab's packages (500 MB, dev only) stay out of the
  app's lockfile and `npm ci`. The extension has its own lockfile and
  takes the device package as `file:../device`, built by the root's
  `npm ci`.
- **No Python package yet.** Installing is copying `labextension/` into
  a `labextensions` folder: Ganymede's data dir (which `ganymede serve`
  always searches), `--labextensions-path`, or Jupyter's data dir. A
  wheel on PyPI would let `pip` and `ganymede lab extension install`
  install it; that waits for publishing the device package (#567).
- **Session match is answerDevice's.** Each notebook panel has its own
  kernel connection, whose `clientId` is the session id of every
  execute request it sends, so `answerDevice` per panel answers only
  announces from cells that panel ran: another tab or another client
  gets no answer from it. `src/attach.ts`
  follows the panel's kernel as it changes, as the app's
  `attachDevice` does. Consoles don't answer; nothing asked for them.
- **Dialogs are JupyterLab's.** The click-through prompt is a `Dialog`
  with the call's button and Dismiss. The call runs from a capture-phase
  listener on the dialog's node, added before the dialog's own, for the
  accepting click or Enter, so it runs inside the event and the
  browser's user activation covers it (the dialog itself resolves
  later, and swallows Enter's click). `ui.*` are `Dialog`s too; a
  destructive confirm defaults to Cancel, pickDate's input is
  `required` with `min`/`max`, which the dialog's own validation
  checks before OK. Each comes down when the call's signal aborts.
- **Shared helpers.** `askMessage`, `previewText`, and the date-input
  helpers moved from `src/lib/device-remote.ts` to the device package
  (`src/prompt.ts`, exported from `/browser`), with `dateInputType` and
  `dateInputBounds` from `DeviceDialog`, so the app and the extension
  word and parse the same way. `device-remote.ts` re-exports them.

Tests: `e2e/device.spec.ts` in the package, Chromium and WebKit, against
two `ganymede serve`s (with and without the extension, each with empty
data and config dirs) and the real `cdp-node` kernel: writeText,
`ui.confirm` and `info()` through the extension (the write recorded with
`navigator.userActivation.isActive` true, and read back in Chromium); a
second tab on the same kernel sends no comm message at all while the
first answers (checked on the websocket frames, so the test can't pass
with the second tab merely slower; it fails with the session check
removed); without the extension calls fail `unavailable`; alert, prompt
(Enter), actionSheet, pickDate and a cancelled prompt; Enter on the
prompt runs the call (fails without the keydown listener) and Dismiss
answers `cancelled`; an interrupt with `jupyter.signal` takes the
dialog down. CI's new `jupyterlab` job runs them on ubuntu when
`scripts/ci-changes.sh` says the extension, the device package's sources
or CI changed.

Found while testing: once a tab answers, the link is the kernel's
(docs/protocol.md: later `connectDevice` calls reuse it), so a cell
another tab runs on that kernel afterwards shows its prompt in the first
tab. That is how the app's page behaves too; docs/device.md now says so.
