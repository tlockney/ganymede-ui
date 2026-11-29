## 2026-11-29, Off-main-actor secrets store (#574)

Moved `DeviceBridge`'s keychain-backed secrets I/O off the main actor so
`SecItem*` calls (including multi-call notebook renames) no longer block the
main thread.

- **Async `SecretStore` and background `KeychainSecretStore`.** Removed
  `@MainActor` from `SecretStore` and `KeychainSecretStore` in
  `packages/device/swift/Sources/DeviceBridge/Secrets.swift`, made `SecretStore`
  `Sendable` with `async throws` methods, and dispatched all `SecItem*` calls
  onto a shared serial background `DispatchQueue` (`ganymede.device.secrets`,
  `.userInitiated`). Added internal injectable `Operations` on
  `KeychainSecretStore` so tests verify `!Thread.isMainThread`, query flags,
  and every `OSStatus` error path directly without a signed keychain
  entitlement.
- **Serialized `NotebookSecrets` and error propagation.** Made
  `NotebookSecrets`'s store-backed methods (`settle`, `all`, `names`, `value`,
  `save`, `delete`) `async throws` and serialized operations through a FIFO
  `SerialGate` shared per `(UserDefaults, pendingKey)` so bridge calls,
  background `move` settles, and Settings listings cannot interleave. `move`
  still records pending renames synchronously in `UserDefaults` before queuing
  its background settle, and `settle` removes each move incrementally so
  renames appended mid-settle are never lost and `forgetPendingMoves()` stops
  in-flight list edits via a generation counter. `all()` now propagates
  `SecretStoreLocked` and keychain errors rather than swallowing them with
  `try?`.
- **Bridge cancellation.** `DeviceBridge.addSecrets` now reserves a FIFO slot
  and returns a cancel action: cancelling a queued call removes it before it
  touches the store, cancelling an active call suppresses late replies and
  lets an in-progress `settle` finish cleanly before skipping the cancelled
  operation, and queued calls re-read their kernel's current notebook in case
  `notebookMoved` arrived while they waited.
