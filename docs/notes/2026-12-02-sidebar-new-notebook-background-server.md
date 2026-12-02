## 2026-12-02, Sidebar New Notebook under the background server (#1115)

The sidebar's **New Notebook** and **New Notebook Here** (`ContentView.newNotebookFromSidebar`) ran when an editor or terminal tab was active. They rerouted the tab onto the background server (`model.routeLocalTarget`) but still sent the sidebar's `/`-relative folder (`Users/<me>/Notebooks/proj`) to the page's `new-notebook` command. The background server's root is `~/Notebooks`, so that path 404'd.

`newNotebookFromSidebar` now resolves its tab and folder through `WorkspaceTabController.resolveNewNotebookDestination`, as ⌘N without a focused page already did. That function also learned to reroute the requested folder itself: when the base folder was rerouted and a `/`-relative folder was asked for on this device, the requested folder is routed too, so **New Notebook Here** on a subfolder keeps it (`proj/sub`). A requested folder outside the background server's root falls back to the rerouted sidebar root, as before.

Tests: `testResolveNewNotebookDestinationReroutesSidebarFolderOntoBackgroundServer` covers the sidebar root and a clicked subfolder from a local terminal tab, a folder outside the server's root, and a deeper subfolder from a local editor tab. The Swift tests run on the macOS CI runner only; this container can't build `apple/`.
