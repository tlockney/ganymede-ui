## 2026-12-15, journal notifications (#1391)

Last open step of #697: tell the person when the agent in a journal asks
something, or finishes (Thomas, 2026-11-20).

- `src/lib/journal-notify.ts` is the decision, apart from React:
  `shouldNotify(event, state)`. An ask is a Markdown cell with agent
  metadata whose last prose line ends in `?` or that has a line starting
  with an `@` mention (the journal marks the person's request to the agent
  as `@agent`; the agent's request back uses the same form). Fenced code
  doesn't count; code the agent ran and recorded steps never do. It says no
  for: a cell that is no ask, a cell with no id, history (the ids there at
  open), a duplicate (per cell id), the journal in view, and the setting
  off. "Finished" is the last agent leaving the room, with the journal's
  opt-in and the same view and duplicate rules. A cell the person was
  viewing, or that arrived with the setting off, still counts as seen, so it
  doesn't notify later.
- `useJournalNotifications` keeps the state for one `JournalView`: the
  history ids at mount, the notified keys, window focus and visibility, and
  the agents in the room (from the rooms list; unknown is not "left").
- Settings (`journal-notify-settings.ts`, local storage): "Notify when the
  agent asks" (default on; in the Settings sheet and in the journal header,
  which is the only place the apps show it) and "Notify when finished" per
  server and path, which follows a rename or move like the reading position.
- Delivery (`journal-notify-deliver.ts`). In the apps the page posts
  `{id, title, body, path}` to a new `notify` handler
  (`postNotification` in `native.ts`); `JournalNotifications.swift` shows it
  with UNUserNotificationCenter, asking permission the first time, and a tap
  opens the `ganymede://open?path=` link, the existing route (grants and
  windows included). The handler is this device's windows only
  (`Place.Capability.notify`); a connected machine's notebooks aren't opened
  by path on this device. In a browser the Notification API is used only
  when permission is already granted; the page asks only when the person
  turns the setting on. With no permission it shows nothing.
- Not covered: a journal that isn't open as a journal view (another tab, or
  shown as a notebook) isn't watched, and neither are machines' journals the
  person hasn't opened. That needs a rooms-level watcher in the app.
- Tests: `journal-notify.test.ts` (asks, finishes with and without opt-in,
  viewing, duplicate, history, no id, off), `journal-notify-deliver.test.ts`,
  `JournalView.test.tsx` (an ask after open posts to the app, history and the
  viewed journal don't, the per-journal switch), `SettingsSheet.test.tsx`
  (toggle), and Swift `JournalNotificationsTests` (the message, the link a
  tap follows through `AppURL`) and `PlaceTests`. Swift isn't built in the
  Linux container.
- By hand on a Mac and an iPhone (#1205, #1206): with an agent writing to a
  journal in another window, a question notifies and a tap opens the
  journal; none while it is in front; the first one asks permission.
- `docs/apps-journal.md`, "Notifications", with an "Unreleased" note.
