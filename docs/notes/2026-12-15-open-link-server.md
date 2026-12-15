## 2026-12-15, `ganymede://open?server=` opens a notebook on a connected machine (#1385)

App side of ganymede#1111: the server offers `open?server=<URL>&path=<API
path>` links for notebooks it hosts, and the apps open them.

- `RemoteLink.swift` holds the pure parts: `RemoteServerKey.parse` (http or
  https only, host lowercase, brackets off IPv6, default port filled in,
  trailing slashes and query dropped; userinfo refused in a link, ignored
  in a saved machine's URL), `RemoteLink.apiPath` (one leading `/` dropped;
  empty, trailing `/`, `.`/`..` also as `%2e`, `\`, control characters
  refused) and `RemoteLink.match` (first machine in list order whose
  `serverURL` has the same key; remotes without a server URL never match).
- `AppURL`: `open` with `server` is `.openRemote(RemoteLink)`; `server`
  wins over `path`/`folder` and `path` is then required. A bad `server` is
  `noMachine`, a bad `path` is `badValue`.
- Mac (`AppURLHandler`): opens `WindowTarget.machine` through
  `WorkspaceTabs.openTarget`, so an open tab is focused. iPad and iPhone
  (`LinkOpener`, `ContentView.showMachineNotebook`): a tab of the machine's
  place on iPad, the machine's page on iPhone. No match shows "No
  connected machine uses <server>. Add it in Machines to open this
  notebook." A link never adds a machine.
- Decision: several matches pick the first in list order, since two
  machines with one address are the same server.
- Tests: `RemoteLinkTests`, `AppURLTests`, `LinkOpenerTests`. Swift can't be
  built in the Linux container, so none of it has been compiled or run.
