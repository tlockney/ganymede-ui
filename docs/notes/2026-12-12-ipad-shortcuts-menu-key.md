## 2026-12-12, iPad: ⌥⌘/ opens the shortcuts overlay from the Help menu (#1345)

On a real iPad with a hardware keyboard, ⌥⌘/ and `?` did nothing, while
⋯ More › Keyboard Shortcuts opened the overlay. WebKit gives the page a
hardware key only while a text input session is active, so a key in command
mode never reached the page's handler (the simulator showed the same, which
is why `IOSShortcutsOverlayUITests` failed every night, #1248). Native key
commands such as ⌃⌘Z (Zen) did work, so the key had to be a menu key.

- **Menu item.** `IPadCommands` has Help › Keyboard Shortcuts
  (`IPadKeyboardShortcutsButton`, IPadChrome.swift) on ⌥⌘/
  (`AppMenuShortcut.keyboardShortcuts`). Its action makes the page's web
  view first responder when it is in a window and not hidden, as the Mac's
  `KeyboardShortcutsCommand` does, then runs the page's `show-shortcuts`. It
  is disabled until the page is `ready`. `show-shortcuts` already toggles
  (App.tsx closes the overlay when it is up), so the same key closes it; no
  new page command was needed. The Mac keeps the page-owned ⌥⌘/.
- **Rebinding.** The key a person gives Keyboard Shortcuts is the palette
  row `palette:show-shortcuts`, which has no app row. The iPad's
  `app-commands` list now carries an item `menu:keyboard-shortcuts`
  (`IPadMenuCommands.keyboardShortcutsItem`, in the sent list and in
  Settings' list, not in `items`, which is the palette's own table). When
  the page sees it, `registerAppCommands` marks the row app-owned
  (`APP_OWNED_PALETTE`, shortcuts.ts): the item gets no Settings row and no
  palette row of its own, `syncAppKeys` sends the row's key under that id
  (`null` for the default, `''` for none), `problemWith` holds the row to a
  menu key (one keystroke, no `F` key, no Shift with a symbol), and the page
  stops acting on the key (the keyed palette command in App.tsx and the
  overlay's own close key). A browser and the Mac list no such item, so the
  page keeps owning the key there. `?` and `H` stay the page's.
- **Test.** The UI test opens with ⌥⌘/, closes with it and reopens, with the
  warm-up retries (#1218). It has no Esc check: on the simulator a typed Esc
  doesn't reach the overlay's filter (no text input session), so the by-hand
  checklist keeps Esc.

A key stored before this that isn't a menu key (`Alt F6`, a two-keystroke
binding) keeps its row but the menu falls back to ⌥⌘/ (its first keystroke
is sent); rebinding it fixes that. Not checked on a device: whether
UIKit matches ⌥⌘/ from `/` with ⌥ (the simulator reported ÷).
