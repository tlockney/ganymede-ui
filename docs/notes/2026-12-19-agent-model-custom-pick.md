## 2026-12-19, Picking a listed model after Custom… leaves Custom… (#1490)

In Settings › Agent, picking Custom… focuses the Model ID field. Picking a
listed model then put that model's id in Model ID and left the menu on
Custom… (seen on macOS 27). The focused field writes its text back as it
loses the focus, and `customModelTextBinding`'s setter set `customModel`
to true again.

The fix doesn't depend on SwiftUI's focus timing. `SettingsScreen` has a
`modelFieldWritesHeld` flag. It is set wherever the app takes Custom…
away (a listed model picked, the agent turned off, a provider change) and
cleared when Custom… is picked or the field gains the focus. The binding's
setter applies a write only if `AgentModelChoice.acceptsFieldWrite` says so
(not held, and the text differs from the model), so typing a custom ID
still works. `MacAgentSettingsUITests` no longer expects this to fail.
