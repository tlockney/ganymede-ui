## 2026-11-29, Shared named device.secrets (#1020)

Replaced the unregistered per-notebook secrets store with shared named `device.secrets` and per-notebook, per-name ledger grants (`secrets:<name>`, `secrets.set:<name>`, `secrets.delete:<name>`), wired into the Mac, iPad, iPhone, and Share extension bridges and Settings › Device › Secrets.

Key details and lessons:

- `KeychainSecretStore` stays off the main actor on its shared serial `DispatchQueue` (stacked cleanly on #996), now setting `kSecAttrLabel` (`Ganymede secret “<label>”`) only on `SecItemAdd` so `SecItemUpdate` preserves the first-saved display spelling while matching accounts case-insensitively.
- `device.secrets.set` checks existence before prompting so a cell can never squat an unused name, and `device.secrets.delete` never keeps any ledger grant (Don't Allow answers `nil`) so refusing a delete cannot block a later token refresh.
- On macOS, Developer ID builds ship without an embedded provisioning profile, so adding `keychain-access-groups` to macOS targets would fail AMFI launch verification; macOS reuses its team-prefixed `com.apple.security.application-groups` identifier as the shared keychain access group, while iOS targets declare `keychain-access-groups` (`$(AppIdentifierPrefix)ganymede.device`) and `NSFaceIDUsageDescription`.
- Settings › Device › Secrets gates Reveal behind an injectable `DeviceAuthenticator` (`LAContext` `.deviceOwnerAuthentication`), clears revealed values when leaving Settings or deactivating the app, flags secrets unused after 90 days unread or 30 days with no allowed notebook, prunes stamped grants whose files were deleted from an existing folder, and marks unreachable paths (such as unmounted volumes) as "Not found" with Revoke.
