# API reference tab, Mac checks (run api-ref-1160b3)

App: `apple/build/DerivedData-mac/Build/Products/Debug/Ganymede.app`, launched by
full path with `-UITesting --uitest-root /private/tmp/gm-1160b3/root
--uitest-open /private/tmp/gm-1160b3/root/moons.ipynb --uitest-state
<this run>/state-light|state-dark --uitest-appearance light|dark
--uitest-window-size 1400x894`. The system appearance, settings, folders and
Keychain were not changed.

## Screenshots

| File | What it shows |
| --- | --- |
| `01-reference-light.png` | Light. Sidebar Reference tab (⌥⌘7) with the filter "table"; the list has only the `jupyter.table` row under `jupyter`. |
| `01b-files-tab-light.png` | Light. The same window after switching to the Files sidebar tab — the Reference filter is not on screen. |
| `02-filter-persisted-light.png` | Light. Back on the Reference tab: the filter still reads "table" and the list still shows the one row, so it survived the switch (`@SceneStorage`). |
| `03-reference-tab-opened-light.png` | Light. Picking `jupyter.table` in the sidebar opened the reference tab beside the notebook tab and selected it, at `jupyter.table(value, options?)`. |
| `04-page-scrolled-light.png` | Light. The page scrolled away from `jupyter.table` to the `jupyter.sql` section, with both tabs (moons, API Reference) still open. |
| `05-repeat-pick-navigates-light.png` | Light. After scrolling away, picking `jupyter.table` again in the sidebar (same page and anchor, so the same URL) brought the page back to the `jupyter.table` heading — finding 1. |
| `08-settings-help-selects-tab-light.png` | Light. With the moons tab selected and Settings in front, Settings › Help › API Reference selected the existing reference tab in the notebook window (same page) instead of opening the dedicated window. |
| `09-close-tab-no-prompt-light.png` | Light. ⌘W on the reference tab closed only it, with no prompt or sheet; the moons tab remains. |
| `12-reference-dark.png` | Dark (`--uitest-appearance dark`). Sidebar Reference tab, filter "table", the single `jupyter.table` row. |
| `13-reference-beside-notebook-dark.png` | Dark. Reference tab beside the moons tab, scrolled to the `jupyter.sql` section. |
| `16-pick-another-retargets-light.png` | Light. After picking `jupyter.table`, picking `jupyter.sql` retargeted the one reference tab to `jupyter.sql` (still one reference tab beside moons). |
| `17a-moons-selected-light.png` | Light. Before Help: the moons tab is selected; the reference tab is beside it. |
| `17-help-selects-reference-tab-light.png` | Light. After Help › API Reference: the same reference tab is selected at `jupyter.table`; no new tab or window. |
| `15-dedicated-window-dark.png` | Dark. All notebook windows closed (0 windows), then Help › API Reference opened the dedicated reference window (`AXWindow id=api-reference`, no tab strip or sidebar). |

## By-hand checks and results

- ⌥⌘7 shows the Reference sidebar tab — pass (`01`).
- Filter "table" survives switching to Files and back — pass (`01b`, `02`).
- Pick an entry → the tab opens there — pass (`03`).
- Pick another entry → the same tab retargets — pass (`16`).
- Scroll away (or use the page’s outline), then pick the first entry again → the tab goes back to it — pass (`04` → `05`).
- Help › API Reference selects the open reference tab and leaves its page alone — pass (`17a` → `17`).
- Settings › Help › API Reference with a notebook window behind → opens/selects the tab in that window — pass (`08`).
- Close all notebook windows, Help › API Reference → the dedicated window — pass (`15`).
- ⌘W on the reference tab → no prompt — pass (`09`).
- Quit with the reference tab open, relaunch → tab restored at its page — **not observable in this harness**. `-UITesting` sets `NSQuitAlwaysKeepsWindows` to `false` for its defaults suite and the harness deliberately does not persist it (`UITestHarness.swift` ~296, ~340), so the next launch starts a fresh scene with no saved tab set. The path is covered by `testReferenceTabSurvivesASaveAndRestoreThroughAController` (save, encode, decode, restore into a new controller) and `testRestoringATabSetKeepsABackgroundReferenceTabsEntry`.
