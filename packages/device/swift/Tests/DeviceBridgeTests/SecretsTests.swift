@testable import DeviceBridge
import Security
import XCTest

/// Secrets in memory; `locked` makes every call throw as a keychain does
/// before the first unlock.
@MainActor
final class MemorySecretStore: SecretStore {
    var items: [String: String] = [:]
    var locked = false
    /// Writes under this notebook path fail, as a keychain error would.
    var failing: String?

    private func open() throws { if locked { throw SecretStoreLocked() } }

    func read(_ account: String) async throws -> String? {
        try open()
        return items[account]
    }

    func write(_ value: String, to account: String) async throws {
        try open()
        if let failing, account.hasPrefix(failing + "\0") {
            throw DeviceCallError("failed", "the keychain refused")
        }
        items[account] = value
    }

    func delete(_ account: String) async throws -> Bool {
        try open()
        return items.removeValue(forKey: account) != nil
    }

    func accounts() async throws -> [String] {
        try open()
        return Array(items.keys)
    }
}

/// One-shot synchronization gate for deterministic concurrency and
/// cancellation tests without sleeping.
private final class PausePoint: @unchecked Sendable {
    private let lock = NSLock()
    private var arrivedLabel: String?
    private var waiter: CheckedContinuation<String, Never>?
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false

    func pause(label: String) async {
        let notify: CheckedContinuation<String, Never>? = lock.withLock {
            arrivedLabel = label
            let w = waiter
            waiter = nil
            return w
        }
        notify?.resume(returning: label)
        await withCheckedContinuation { continuation in
            let immediate: Bool = lock.withLock {
                if released { return true }
                gate = continuation
                return false
            }
            if immediate { continuation.resume() }
        }
    }

    func waitUntilPaused() async -> String {
        await withCheckedContinuation { continuation in
            let existing: String? = lock.withLock {
                if let arrivedLabel { return arrivedLabel }
                waiter = continuation
                return nil
            }
            if let existing { continuation.resume(returning: existing) }
        }
    }

    func resume() {
        let toResume: CheckedContinuation<Void, Never>? = lock.withLock {
            released = true
            let g = gate
            gate = nil
            return g
        }
        toResume?.resume()
    }
}

/// Off-main-actor secret store with programmable pause points so tests can
/// interleave concurrent bridge calls, renames, and cancellations.
private final class GatedSecretStore: SecretStore, @unchecked Sendable {
    enum Op: String, Equatable, Sendable {
        case read, write, delete, accounts
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "ganymede.device.secrets.test-gated")
    private var items: [String: String]
    private var locked = false
    private var failing: String?
    private var pauses: [(predicate: @Sendable (Op, String) -> Bool, point: PausePoint)] = []

    init(initial: [String: String] = [:]) {
        self.items = initial
    }

    func snapshot() -> [String: String] { lock.withLock { items } }
    func setLocked(_ value: Bool) { lock.withLock { locked = value } }
    func setFailing(_ notebook: String?) { lock.withLock { failing = notebook } }

    func pauseOnce(matching predicate: @escaping @Sendable (Op, String) -> Bool) -> PausePoint {
        let point = PausePoint()
        lock.withLock {
            pauses.append((predicate, point))
        }
        return point
    }

    private func takePause(op: Op, account: String) -> PausePoint? {
        lock.withLock {
            guard let index = pauses.firstIndex(where: { $0.predicate(op, account) }) else { return nil }
            return pauses.remove(at: index).point
        }
    }

    private func runOffMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    func read(_ account: String) async throws -> String? {
        if let point = takePause(op: .read, account: account) {
            await point.pause(label: "read:\(account)")
        }
        return try await runOffMain { [self] in
            try lock.withLock {
                if locked { throw SecretStoreLocked() }
                return items[account]
            }
        }
    }

    func write(_ value: String, to account: String) async throws {
        if let point = takePause(op: .write, account: account) {
            await point.pause(label: "write:\(account)")
        }
        try await runOffMain { [self] in
            try lock.withLock {
                if locked { throw SecretStoreLocked() }
                if let failing, account.hasPrefix(failing + "\0") {
                    throw DeviceCallError("failed", "the keychain refused")
                }
                items[account] = value
            }
        }
    }

    func delete(_ account: String) async throws -> Bool {
        if let point = takePause(op: .delete, account: account) {
            await point.pause(label: "delete:\(account)")
        }
        return try await runOffMain { [self] in
            try lock.withLock {
                if locked { throw SecretStoreLocked() }
                return items.removeValue(forKey: account) != nil
            }
        }
    }

    func accounts() async throws -> [String] {
        if let point = takePause(op: .accounts, account: "") {
            await point.pause(label: "accounts")
        }
        return try await runOffMain { [self] in
            try lock.withLock {
                if locked { throw SecretStoreLocked() }
                return Array(items.keys)
            }
        }
    }
}

/// Thread-safe fake backing `KeychainSecretStore.Operations` to verify that
/// `KeychainSecretStore` runs every `SecItem*` call off the main thread,
/// sets the expected query attributes, and propagates every `OSStatus` error.
private final class FakeKeychainBackend: @unchecked Sendable {
    struct QuerySnapshot: Sendable {
        let service: String?
        let accessGroup: String?
        let synchronizable: Bool?
        let accessible: String?
        let dataProtection: Bool?
    }

    private let lock = NSLock()
    private var storage: [String: Data] = [:]
    private var mainThreadFlags: [Bool] = []
    private var lastAddQuery: QuerySnapshot?
    private var addCount = 0
    private var updateCount = 0
    private var forcedStatus: OSStatus?
    private var forcedAddStatus: OSStatus?

    func snapshotMainThreadFlags() -> [Bool] { lock.withLock { mainThreadFlags } }
    func snapshotLastAddQuery() -> QuerySnapshot? { lock.withLock { lastAddQuery } }
    func snapshotAddCount() -> Int { lock.withLock { addCount } }
    func snapshotUpdateCount() -> Int { lock.withLock { updateCount } }
    func setRaw(_ data: Data, for account: String) { lock.withLock { storage[account] = data } }
    func setForcedStatus(_ status: OSStatus?) { lock.withLock { forcedStatus = status } }
    func setForcedAddStatus(_ status: OSStatus?) { lock.withLock { forcedAddStatus = status } }

    var operations: KeychainSecretStore.Operations {
        KeychainSecretStore.Operations(
            copyMatching: { [self] query, result in
                lock.withLock {
                    mainThreadFlags.append(Thread.isMainThread)
                    let dict = query as? [String: Any] ?? [:]
                    if let forcedStatus { return forcedStatus }
                    if let account = dict[kSecAttrAccount as String] as? String {
                        guard let data = storage[account] else { return errSecItemNotFound }
                        result?.pointee = data as CFData
                        return errSecSuccess
                    }
                    guard !storage.isEmpty else { return errSecItemNotFound }
                    let attrs: [[String: Any]] = storage.keys.map { [kSecAttrAccount as String: $0] }
                    result?.pointee = attrs as CFArray
                    return errSecSuccess
                }
            },
            add: { [self] attributes, _ in
                lock.withLock {
                    mainThreadFlags.append(Thread.isMainThread)
                    addCount += 1
                    let dict = attributes as? [String: Any] ?? [:]
                    #if os(macOS)
                    let dataProtection = dict[kSecUseDataProtectionKeychain as String] as? Bool
                    #else
                    let dataProtection: Bool? = nil
                    #endif
                    lastAddQuery = QuerySnapshot(
                        service: dict[kSecAttrService as String] as? String,
                        accessGroup: dict[kSecAttrAccessGroup as String] as? String,
                        synchronizable: dict[kSecAttrSynchronizable as String] as? Bool,
                        accessible: dict[kSecAttrAccessible as String] as? String,
                        dataProtection: dataProtection
                    )
                    if let forcedAddStatus { return forcedAddStatus }
                    if let forcedStatus { return forcedStatus }
                    guard let account = dict[kSecAttrAccount as String] as? String,
                          let data = dict[kSecValueData as String] as? Data
                    else { return errSecParam }
                    if storage[account] != nil { return errSecDuplicateItem }
                    storage[account] = data
                    return errSecSuccess
                }
            },
            update: { [self] query, attributes in
                lock.withLock {
                    mainThreadFlags.append(Thread.isMainThread)
                    updateCount += 1
                    if let forcedStatus { return forcedStatus }
                    let q = query as? [String: Any] ?? [:]
                    let a = attributes as? [String: Any] ?? [:]
                    guard let account = q[kSecAttrAccount as String] as? String,
                          let data = a[kSecValueData as String] as? Data
                    else { return errSecParam }
                    guard storage[account] != nil else { return errSecItemNotFound }
                    storage[account] = data
                    return errSecSuccess
                }
            },
            delete: { [self] query in
                lock.withLock {
                    mainThreadFlags.append(Thread.isMainThread)
                    if let forcedStatus { return forcedStatus }
                    let q = query as? [String: Any] ?? [:]
                    guard let account = q[kSecAttrAccount as String] as? String else { return errSecParam }
                    return storage.removeValue(forKey: account) != nil ? errSecSuccess : errSecItemNotFound
                }
            }
        )
    }
}

/// `device.secrets` (docs/phase-3.md, part 2) against a fake keychain.
@MainActor
final class SecretsTests: XCTestCase {
    private var store: MemorySecretStore!
    private var defaults: UserDefaults!
    private var bridge: DeviceBridge!
    private var nextID = 1

    override func setUp() async throws {
        store = MemorySecretStore()
        defaults = UserDefaults(suiteName: "secrets-\(UUID().uuidString)")
        bridge = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        bridge.addSecrets(NotebookSecrets(store: store, defaults: defaults))
        for (owner, notebook) in [(1, "/n/A.ipynb"), (2, "/n/B.ipynb")] {
            bridge.setNotebook(notebook, for: owner)
            bridge.ledger.record(.always, notebook: notebook, capability: "secrets")
        }
    }

    private func call(_ method: String, _ params: [String: Any] = [:], owner: Int = 1, on target: DeviceBridge? = nil) async -> [String: Any] {
        let id = nextID
        nextID += 1
        let activeBridge = target ?? bridge!
        return await withCheckedContinuation { done in
            activeBridge.respond(to: ["id": id, "owner": owner, "method": method, "params": params]) { done.resume(returning: $0) }
        }
    }

    private func code(_ reply: [String: Any]?) -> String? {
        (reply?["error"] as? [String: Any])?["code"] as? String
    }

    func testANotebookSetsReadsListsAndDeletes() async {
        let r1 = await call("secrets.get", ["name": "github"])
        XCTAssertTrue(r1["result"] is NSNull)
        let r2 = await call("secrets.set", ["name": "github", "value": "tok"])
        XCTAssertTrue(r2["result"] is NSNull)
        let r3 = await call("secrets.set", ["name": "api", "value": "key"])
        XCTAssertTrue(r3["result"] is NSNull)
        let r4 = await call("secrets.get", ["name": "github"])
        XCTAssertEqual(r4["result"] as? String, "tok")
        let r5 = await call("secrets.list")
        XCTAssertEqual(r5["result"] as? [String], ["api", "github"])
        let r6 = await call("secrets.delete", ["name": "github"])
        XCTAssertEqual(r6["result"] as? Bool, true)
        let r7 = await call("secrets.delete", ["name": "github"])
        XCTAssertEqual(r7["result"] as? Bool, false)
        XCTAssertEqual(store.items, ["/n/A.ipynb\0api": "key"], "keyed by notebook and name")
    }

    func testASecondNotebookCantSeeIt() async {
        _ = await call("secrets.set", ["name": "github", "value": "tok"])
        let r1 = await call("secrets.get", ["name": "github"], owner: 2)
        XCTAssertTrue(r1["result"] is NSNull)
        let r2 = await call("secrets.list", owner: 2)
        XCTAssertEqual(r2["result"] as? [String], [])
        let r3 = await call("secrets.delete", ["name": "github"], owner: 2)
        XCTAssertEqual(r3["result"] as? Bool, false)
        let r4 = await call("secrets.get", ["name": "github"])
        XCTAssertEqual(r4["result"] as? String, "tok")
    }

    func testARenameKeepsThem() async throws {
        _ = await call("secrets.set", ["name": "github", "value": "tok"])
        bridge.notebookMoved(from: "/n/A.ipynb", to: "/n/C.ipynb")
        let got = await call("secrets.get", ["name": "github"])
        XCTAssertEqual(got["result"] as? String, "tok", "the kernel and its kept answer moved too")
        XCTAssertEqual(store.items, ["/n/C.ipynb\0github": "tok"])
        let all = try await NotebookSecrets(store: store, defaults: defaults).all()
        XCTAssertEqual(all, [NotebookSecret(notebook: "/n/C.ipynb", name: "github")])
    }

    func testARenameWhileLockedAppliesOnceUnlocked() async {
        _ = await call("secrets.set", ["name": "github", "value": "tok"])
        store.locked = true
        bridge.notebookMoved(from: "/n/A.ipynb", to: "/n/C.ipynb")
        XCTAssertEqual(NotebookSecrets(store: store, defaults: defaults).pendingMoves.map { $0.to }, ["/n/C.ipynb"], "kept, even across a relaunch")
        // A new notebook saved at the old path, granted secrets.
        bridge.setNotebook("/n/A.ipynb", for: 3)
        bridge.ledger.record(.always, notebook: "/n/A.ipynb", capability: "secrets")
        let lockedReply = await call("secrets.get", ["name": "github"], owner: 3)
        XCTAssertEqual(code(lockedReply), "unavailable", "still locked")
        store.locked = false
        let oldPathReply = await call("secrets.get", ["name": "github"], owner: 3)
        XCTAssertTrue(oldPathReply["result"] is NSNull, "the rename applied first")
        let movedReply = await call("secrets.get", ["name": "github"])
        XCTAssertEqual(movedReply["result"] as? String, "tok")
        XCTAssertTrue(NotebookSecrets(store: store, defaults: defaults).pendingMoves.isEmpty)
    }

    func testAStuckRenameBlocksOnlyItsPaths() async throws {
        _ = await call("secrets.set", ["name": "github", "value": "tok"])
        _ = await call("secrets.set", ["name": "b", "value": "2"], owner: 2)
        store.locked = true
        bridge.notebookMoved(from: "/n/A.ipynb", to: "/n/C.ipynb")
        store.locked = false
        store.failing = "/n/C.ipynb"
        let failedReply = await call("secrets.get", ["name": "github"])
        XCTAssertEqual(code(failedReply), "failed", "the moved notebook waits")
        let otherReply = await call("secrets.get", ["name": "b"], owner: 2)
        XCTAssertEqual(otherReply["result"] as? String, "2", "another notebook doesn't")
        let settings = NotebookSecrets(store: store, defaults: defaults)
        settings.forgetPendingMoves()
        XCTAssertTrue(settings.pendingMoves.isEmpty)
        let all = try await settings.all()
        XCTAssertEqual(all.map(\.notebook), ["/n/A.ipynb", "/n/B.ipynb"], "left where Settings can delete it")
    }

    func testALedgerDenyRejectsDenied() async {
        bridge.ledger.record(.deny, notebook: "/n/A.ipynb", capability: "secrets")
        let r1 = await call("secrets.set", ["name": "github", "value": "tok"])
        XCTAssertEqual(code(r1), "denied")
        let r2 = await call("secrets.list")
        XCTAssertEqual(code(r2), "denied")
        XCTAssertTrue(store.items.isEmpty)
        let r3 = await call("secrets.authorizationStatus")
        XCTAssertEqual(r3["result"] as? String, "denied")
    }

    func testALockedKeychainIsUnavailable() async {
        store.locked = true
        let reply = await call("secrets.get", ["name": "github"])
        XCTAssertEqual(code(reply), "unavailable")
        do {
            _ = try await NotebookSecrets(store: store, defaults: defaults).all()
            XCTFail("expected SecretStoreLocked to propagate from all()")
        } catch is SecretStoreLocked {
            // Expected: never swallow keychain lock errors.
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testBadNamesAndValuesFail() async {
        let r1 = await call("secrets.get", ["name": ""])
        XCTAssertEqual(code(r1), "failed")
        let r2 = await call("secrets.get", ["name": String(repeating: "x", count: 129)])
        XCTAssertEqual(code(r2), "failed")
        let r3 = await call("secrets.get", ["name": "a\0b"])
        XCTAssertEqual(code(r3), "failed")
        let r4 = await call("secrets.set", ["name": "a", "value": 1])
        XCTAssertEqual(code(r4), "failed")
        let r5 = await call("secrets.set", ["name": "a", "value": String(repeating: "é", count: 32 * 1024 + 1)])
        XCTAssertEqual(code(r5), "failed")
        XCTAssertTrue(store.items.isEmpty)
        let r6 = await call("secrets.set", ["name": "a", "value": String(repeating: "x", count: 64 * 1024)])
        XCTAssertTrue(r6["result"] is NSNull)
    }

    func testSettingsDeletesANotebooksSecrets() async throws {
        _ = await call("secrets.set", ["name": "a", "value": "1"])
        _ = await call("secrets.set", ["name": "b", "value": "2"])
        _ = await call("secrets.set", ["name": "a", "value": "3"], owner: 2)
        let settings = NotebookSecrets(store: store, defaults: defaults)
        try await settings.delete(notebook: "/n/A.ipynb")
        let remaining = try await settings.all()
        XCTAssertEqual(remaining, [NotebookSecret(notebook: "/n/B.ipynb", name: "a")])
    }

    /// Proves `KeychainSecretStore` runs every `SecItem*` call on its
    /// background serial queue (`!Thread.isMainThread`), both directly and
    /// through `DeviceBridge.addSecrets`, and sets the expected query flags.
    func testKeychainSecretStoreRunsOffMainThread() async throws {
        let backend = FakeKeychainBackend()
        let keychain = KeychainSecretStore(accessGroup: "TEAM.ganymede.device", ops: backend.operations)
        let suite = UserDefaults(suiteName: "secrets-kc-\(UUID().uuidString)")!
        let kcBridge = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        kcBridge.addSecrets(NotebookSecrets(store: keychain, defaults: suite))
        kcBridge.setNotebook("/n/A.ipynb", for: 1)
        kcBridge.ledger.record(.always, notebook: "/n/A.ipynb", capability: "secrets")

        XCTAssertTrue(Thread.isMainThread, "test runs on the main actor")

        // Missing read / accounts / delete
        let missing = try await keychain.read("/n/A.ipynb\0missing")
        XCTAssertNil(missing)
        let emptyAccounts = try await keychain.accounts()
        XCTAssertEqual(emptyAccounts, [])
        let missingDelete = try await keychain.delete("/n/A.ipynb\0missing")
        XCTAssertFalse(missingDelete)

        // Write via bridge (SecItemUpdate -> errSecItemNotFound -> SecItemAdd),
        // update via bridge (SecItemUpdate -> errSecSuccess), read, list, delete.
        let set1 = await call("secrets.set", ["name": "github", "value": "v1"], on: kcBridge)
        XCTAssertTrue(set1["result"] is NSNull)
        XCTAssertEqual(backend.snapshotUpdateCount(), 1)
        XCTAssertEqual(backend.snapshotAddCount(), 1)

        let query = try XCTUnwrap(backend.snapshotLastAddQuery())
        XCTAssertEqual(query.service, KeychainSecretStore.service)
        XCTAssertEqual(query.accessGroup, "TEAM.ganymede.device")
        XCTAssertEqual(query.synchronizable, false)
        XCTAssertEqual(query.accessible, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #if os(macOS)
        XCTAssertEqual(query.dataProtection, true)
        #endif

        let set2 = await call("secrets.set", ["name": "github", "value": "v2"], on: kcBridge)
        XCTAssertTrue(set2["result"] is NSNull)
        XCTAssertEqual(backend.snapshotUpdateCount(), 2)
        XCTAssertEqual(backend.snapshotAddCount(), 1, "update succeeded without calling add")

        let got = await call("secrets.get", ["name": "github"], on: kcBridge)
        XCTAssertEqual(got["result"] as? String, "v2")

        let listed = await call("secrets.list", on: kcBridge)
        XCTAssertEqual(listed["result"] as? [String], ["github"])

        let deleted = await call("secrets.delete", ["name": "github"], on: kcBridge)
        XCTAssertEqual(deleted["result"] as? Bool, true)

        let flags = backend.snapshotMainThreadFlags()
        XCTAssertGreaterThanOrEqual(flags.count, 8, "every SecItem* call was recorded")
        XCTAssertTrue(flags.allSatisfy { !$0 }, "every SecItem* call must run off the main thread, got: \(flags)")
    }

    /// Proves every Security framework error propagates cleanly and is never
    /// swallowed (`errSecInteractionNotAllowed` -> `SecretStoreLocked` ->
    /// `unavailable`; other statuses and non-UTF-8 data -> `failed`).
    func testKeychainSecretStorePropagatesErrorsWithoutSwallowing() async {
        let backend = FakeKeychainBackend()
        let keychain = KeychainSecretStore(ops: backend.operations)
        let suite = UserDefaults(suiteName: "secrets-err-\(UUID().uuidString)")!
        let secrets = NotebookSecrets(store: keychain, defaults: suite)
        let kcBridge = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        kcBridge.addSecrets(secrets)
        kcBridge.setNotebook("/n/A.ipynb", for: 1)
        kcBridge.ledger.record(.always, notebook: "/n/A.ipynb", capability: "secrets")

        // errSecInteractionNotAllowed -> SecretStoreLocked -> unavailable
        backend.setForcedStatus(errSecInteractionNotAllowed)
        let lockedGet = await call("secrets.get", ["name": "k"], on: kcBridge)
        XCTAssertEqual(code(lockedGet), "unavailable")
        let lockedSet = await call("secrets.set", ["name": "k", "value": "v"], on: kcBridge)
        XCTAssertEqual(code(lockedSet), "unavailable")
        XCTAssertEqual(backend.snapshotAddCount(), 0, "update error must not fall through to SecItemAdd")
        let lockedDelete = await call("secrets.delete", ["name": "k"], on: kcBridge)
        XCTAssertEqual(code(lockedDelete), "unavailable")
        let lockedList = await call("secrets.list", on: kcBridge)
        XCTAssertEqual(code(lockedList), "unavailable")
        do {
            _ = try await secrets.all()
            XCTFail("expected SecretStoreLocked from all()")
        } catch is SecretStoreLocked {
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        // Other Security framework error -> DeviceCallError("failed", ...)
        backend.setForcedStatus(errSecAuthFailed)
        let failedGet = await call("secrets.get", ["name": "k"], on: kcBridge)
        XCTAssertEqual(code(failedGet), "failed")
        let failedSet = await call("secrets.set", ["name": "k", "value": "v"], on: kcBridge)
        XCTAssertEqual(code(failedSet), "failed")
        XCTAssertEqual(backend.snapshotAddCount(), 0, "non-not-found update error must not fall through to SecItemAdd")
        do {
            _ = try await secrets.all()
            XCTFail("expected DeviceCallError from all()")
        } catch let error as DeviceCallError {
            XCTAssertEqual(error.code, "failed")
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        // SecItemAdd error propagates after SecItemUpdate returns errSecItemNotFound
        backend.setForcedStatus(nil)
        backend.setForcedAddStatus(errSecAuthFailed)
        let failedAdd = await call("secrets.set", ["name": "k", "value": "v"], on: kcBridge)
        XCTAssertEqual(code(failedAdd), "failed")
        XCTAssertEqual(backend.snapshotAddCount(), 1)

        // Non-UTF-8 data -> failed
        backend.setForcedAddStatus(nil)
        backend.setRaw(Data([0xFF, 0xFE]), for: "/n/A.ipynb\0bad")
        let badText = await call("secrets.get", ["name": "bad"], on: kcBridge)
        XCTAssertEqual(code(badText), "failed")

        let flags = backend.snapshotMainThreadFlags()
        XCTAssertTrue(flags.allSatisfy { !$0 }, "all error-path SecItem* calls ran off the main thread")
    }

    /// Verifies FIFO serialization across concurrent `set`/`get`/`list`,
    /// overlapping `notebookMoved` renames (preserving appended `pendingMoves`),
    /// and a second `NotebookSecrets` instance sharing the same `UserDefaults`.
    func testConcurrentOperationsAndMovesPreserveOrderingAndPendingMoves() async throws {
        let gated = GatedSecretStore(initial: ["/n/B.ipynb\0other": "2"])
        let suite = UserDefaults(suiteName: "secrets-order-\(UUID().uuidString)")!
        let bridgeSecrets = NotebookSecrets(store: gated, defaults: suite)
        let gatedBridge = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        gatedBridge.addSecrets(bridgeSecrets)
        for (owner, notebook) in [(1, "/n/A.ipynb"), (2, "/n/B.ipynb")] {
            gatedBridge.setNotebook(notebook, for: owner)
            gatedBridge.ledger.record(.always, notebook: notebook, capability: "secrets")
        }

        // Part 1: Pause `set` on A, queue `notebookMoved(A -> C)` and `get` on C behind it.
        let writePause = gated.pauseOnce { op, account in op == .write && account == "/n/A.ipynb\0github" }
        var setReply: [String: Any]?
        var getCReply: [String: Any]?
        let getCDone = expectation(description: "get on C")

        gatedBridge.respond(to: ["id": 10, "owner": 1, "method": "secrets.set", "params": ["name": "github", "value": "tok"]]) { setReply = $0 }
        let pausedAt = await writePause.waitUntilPaused()
        XCTAssertEqual(pausedAt, "write:/n/A.ipynb\0github")

        gatedBridge.notebookMoved(from: "/n/A.ipynb", to: "/n/C.ipynb")
        gatedBridge.respond(to: ["id": 11, "owner": 1, "method": "secrets.get", "params": ["name": "github"]]) {
            getCReply = $0
            getCDone.fulfill()
        }
        XCTAssertNil(getCReply, "get must wait for the in-flight write and rename")

        writePause.resume()
        await fulfillment(of: [getCDone], timeout: 5)
        XCTAssertTrue(setReply?["result"] is NSNull)
        XCTAssertEqual(getCReply?["result"] as? String, "tok", "write on A finished before rename A -> C, then get read C")

        // Part 2: Pause a rename `C -> D` mid-apply, then append `D -> E` and `B -> F`
        // while `C -> D` is actively settling, and queue bridge reads + a second
        // `NotebookSecrets` instance's `all()` concurrently.
        let movePause = gated.pauseOnce { op, account in op == .write && account == "/n/D.ipynb\0github" }
        gatedBridge.notebookMoved(from: "/n/C.ipynb", to: "/n/D.ipynb")
        let pausedMove = await movePause.waitUntilPaused()
        XCTAssertEqual(pausedMove, "write:/n/D.ipynb\0github")

        gatedBridge.notebookMoved(from: "/n/D.ipynb", to: "/n/E.ipynb")
        gatedBridge.notebookMoved(from: "/n/B.ipynb", to: "/n/F.ipynb")
        XCTAssertEqual(bridgeSecrets.pendingMoves.map(\.to), ["/n/D.ipynb", "/n/E.ipynb", "/n/F.ipynb"])

        var listEReply: [String: Any]?
        var getFReply: [String: Any]?
        let listEDone = expectation(description: "list on E")
        let getFDone = expectation(description: "get on F")
        gatedBridge.respond(to: ["id": 12, "owner": 1, "method": "secrets.list", "params": [:]]) {
            listEReply = $0
            listEDone.fulfill()
        }
        gatedBridge.respond(to: ["id": 13, "owner": 2, "method": "secrets.get", "params": ["name": "other"]]) {
            getFReply = $0
            getFDone.fulfill()
        }
        let settingsTask = Task { @MainActor in
            try await NotebookSecrets(store: gated, defaults: suite).all()
        }

        movePause.resume()
        await fulfillment(of: [listEDone, getFDone], timeout: 5)
        let settingsAll = try await settingsTask.value

        XCTAssertEqual(listEReply?["result"] as? [String], ["github"])
        XCTAssertEqual(getFReply?["result"] as? String, "2")
        XCTAssertEqual(settingsAll, [
            NotebookSecret(notebook: "/n/E.ipynb", name: "github"),
            NotebookSecret(notebook: "/n/F.ipynb", name: "other"),
        ])
        XCTAssertEqual(gated.snapshot(), [
            "/n/E.ipynb\0github": "tok",
            "/n/F.ipynb\0other": "2",
        ])
        XCTAssertTrue(bridgeSecrets.pendingMoves.isEmpty, "every chained and appended move applied and cleared")
    }

    /// Covers cancellation of bridge calls in all three windows:
    /// 1. Cancelled while queued behind an earlier call (never touches store).
    /// 2. Cancelled while its own store call is in-flight (single cancelled reply, gate released).
    /// 3. Cancelled halfway through a multi-step rename settle (rename finishes cleanly,
    ///    cancelled write is skipped, single cancelled reply).
    func testCancellingQueuedAndInFlightBridgeCalls() async {
        let gated = GatedSecretStore(initial: [
            "/n/A.ipynb\0first": "1",
            "/n/A.ipynb\0second": "2",
        ])
        let suite = UserDefaults(suiteName: "secrets-cancel-\(UUID().uuidString)")!
        let gatedBridge = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        gatedBridge.addSecrets(NotebookSecrets(store: gated, defaults: suite))
        gatedBridge.setNotebook("/n/A.ipynb", for: 1)
        gatedBridge.ledger.record(.always, notebook: "/n/A.ipynb", capability: "secrets")

        // 1. Cancel a queued `secrets.set` while an earlier `secrets.get` is paused.
        let readPause = gated.pauseOnce { op, account in op == .read && account == "/n/A.ipynb\0first" }
        var firstReplies: [[String: Any]] = []
        var queuedReplies: [[String: Any]] = []
        let firstDone = expectation(description: "first get")
        gatedBridge.respond(to: ["id": 100, "owner": 1, "method": "secrets.get", "params": ["name": "first"]]) {
            firstReplies.append($0)
            firstDone.fulfill()
        }
        _ = await readPause.waitUntilPaused()

        gatedBridge.respond(to: ["id": 101, "owner": 1, "method": "secrets.set", "params": ["name": "cancelled", "value": "no"]]) {
            queuedReplies.append($0)
        }
        _ = gatedBridge.handle(["cancel": true, "id": 101])
        XCTAssertEqual(queuedReplies.count, 1)
        XCTAssertEqual(code(queuedReplies.first), "cancelled")

        readPause.resume()
        await fulfillment(of: [firstDone], timeout: 5)
        XCTAssertEqual(firstReplies.count, 1)
        XCTAssertEqual(firstReplies.first?["result"] as? String, "1")
        XCTAssertNil(gated.snapshot()["/n/A.ipynb\0cancelled"], "cancelled queued write must never run")
        XCTAssertEqual(queuedReplies.count, 1, "reply must never be called twice")

        // 2. Cancel an active in-flight `secrets.get` while suspended on the store.
        let inflightPause = gated.pauseOnce { op, account in op == .read && account == "/n/A.ipynb\0second" }
        var inflightReplies: [[String: Any]] = []
        gatedBridge.respond(to: ["id": 102, "owner": 1, "method": "secrets.get", "params": ["name": "second"]]) {
            inflightReplies.append($0)
        }
        _ = await inflightPause.waitUntilPaused()
        _ = gatedBridge.handle(["cancel": true, "id": 102])
        XCTAssertEqual(inflightReplies.count, 1)
        XCTAssertEqual(code(inflightReplies.first), "cancelled")
        inflightPause.resume()

        // A follow-up call proves the gate was released cleanly and the
        // finished store call did not double-reply call 102.
        let followUp = await call("secrets.get", ["name": "second"], on: gatedBridge)
        XCTAssertEqual(followUp["result"] as? String, "2")
        XCTAssertEqual(inflightReplies.count, 1, "in-flight cancel must not double-reply after store completes")

        // 3. Cancel a `secrets.set` mid-`settle` of a multi-secret rename:
        //    the rename must finish both secrets cleanly, while the cancelled
        //    write itself is skipped.
        gated.setLocked(true)
        gatedBridge.notebookMoved(from: "/n/A.ipynb", to: "/n/C.ipynb")
        // Wait for move's failed settle to release the gate by observing a locked call.
        let stillLocked = await call("secrets.list", on: gatedBridge)
        XCTAssertEqual(code(stillLocked), "unavailable")
        gated.setLocked(false)

        let midSettlePause = gated.pauseOnce { op, account in op == .write && account == "/n/C.ipynb\0first" }
        var midSettleReplies: [[String: Any]] = []
        gatedBridge.respond(to: ["id": 103, "owner": 1, "method": "secrets.set", "params": ["name": "third", "value": "nope"]]) {
            midSettleReplies.append($0)
        }
        _ = await midSettlePause.waitUntilPaused()
        _ = gatedBridge.handle(["cancel": true, "id": 103])
        XCTAssertEqual(midSettleReplies.count, 1)
        XCTAssertEqual(code(midSettleReplies.first), "cancelled")
        midSettlePause.resume()

        let listedAfter = await call("secrets.list", on: gatedBridge)
        XCTAssertEqual(listedAfter["result"] as? [String], ["first", "second"], "rename completed cleanly without running the cancelled write")
        XCTAssertEqual(gated.snapshot(), [
            "/n/C.ipynb\0first": "1",
            "/n/C.ipynb\0second": "2",
        ])
        XCTAssertTrue(NotebookSecrets(store: gated, defaults: suite).pendingMoves.isEmpty)
        XCTAssertEqual(midSettleReplies.count, 1)
    }

    /// Calling `forgetPendingMoves()` while a failing `settle` is in-flight
    /// must not resurrect the forgotten move or erase a newly-queued move.
    func testForgetPendingMovesDuringFailingSettleDoesNotResurrectMoves() async throws {
        let gated = GatedSecretStore(initial: [
            "/n/A.ipynb\0a": "1",
            "/n/B.ipynb\0b": "2",
        ])
        let suite = UserDefaults(suiteName: "secrets-forget-\(UUID().uuidString)")!
        let secrets = NotebookSecrets(store: gated, defaults: suite)

        gated.setLocked(true)
        secrets.move(from: "/n/A.ipynb", to: "/n/C.ipynb")
        try await secrets.settle()
        gated.setLocked(false)
        gated.setFailing("/n/C.ipynb")

        let failPause = gated.pauseOnce { op, account in op == .write && account == "/n/C.ipynb\0a" }
        let settleTask = Task { @MainActor in
            try await secrets.settle(for: "/n/C.ipynb")
        }
        _ = await failPause.waitUntilPaused()

        secrets.forgetPendingMoves()
        XCTAssertTrue(secrets.pendingMoves.isEmpty)
        secrets.move(from: "/n/B.ipynb", to: "/n/D.ipynb")

        failPause.resume()
        try await settleTask.value

        let all = try await secrets.all()
        XCTAssertEqual(all, [
            NotebookSecret(notebook: "/n/A.ipynb", name: "a"),
            NotebookSecret(notebook: "/n/D.ipynb", name: "b"),
        ])
        XCTAssertTrue(secrets.pendingMoves.isEmpty)
    }

    /// Cancelling a direct `NotebookSecrets` async call while queued behind
    /// another operation throws `CancellationError` immediately without waiting.
    func testCancellingDirectNotebookSecretsCallWhileQueued() async throws {
        let gated = GatedSecretStore(initial: ["/n/A.ipynb\0k": "v"])
        let suite = UserDefaults(suiteName: "secrets-direct-cancel-\(UUID().uuidString)")!
        let secrets = NotebookSecrets(store: gated, defaults: suite)

        let readPause = gated.pauseOnce { op, account in op == .read && account == "/n/A.ipynb\0k" }
        let first = Task { @MainActor in
            try await secrets.value("k", notebook: "/n/A.ipynb")
        }
        _ = await readPause.waitUntilPaused()

        let queued = Task { @MainActor in
            try await secrets.save("new", name: "other", notebook: "/n/A.ipynb")
        }
        await Task.yield()
        queued.cancel()

        do {
            try await queued.value
            XCTFail("expected CancellationError while queued")
        } catch is CancellationError {
            // Expected promptly before `readPause.resume()`.
        }

        readPause.resume()
        let value = try await first.value
        XCTAssertEqual(value, "v")
        XCTAssertNil(gated.snapshot()["/n/A.ipynb\0other"])
    }

    /// A `secrets.*` call queued behind another operation resolves its kernel's
    /// current notebook once it starts, so a `notebookMoved` arriving while it
    /// waited never causes it to read under the stale pre-rename path.
    func testQueuedCallFollowsNotebookMovedWhileWaiting() async {
        let gated = GatedSecretStore(initial: [
            "/n/A.ipynb\0github": "tok",
            "/n/B.ipynb\0other": "2",
        ])
        let suite = UserDefaults(suiteName: "secrets-queued-move-\(UUID().uuidString)")!
        let gatedBridge = DeviceBridge(clipboard: nil, ledger: PermissionLedger(store: MemoryLedgerStore()), appVersion: "")
        gatedBridge.addSecrets(NotebookSecrets(store: gated, defaults: suite))
        for (owner, notebook) in [(1, "/n/A.ipynb"), (2, "/n/B.ipynb")] {
            gatedBridge.setNotebook(notebook, for: owner)
            gatedBridge.ledger.record(.always, notebook: notebook, capability: "secrets")
        }

        let bPause = gated.pauseOnce { op, account in op == .read && account == "/n/B.ipynb\0other" }
        let bDone = expectation(description: "B read")
        let aDone = expectation(description: "A read after move")
        var bReply: [String: Any]?
        var aReply: [String: Any]?

        gatedBridge.respond(to: ["id": 200, "owner": 2, "method": "secrets.get", "params": ["name": "other"]]) {
            bReply = $0
            bDone.fulfill()
        }
        _ = await bPause.waitUntilPaused()

        // Queue owner 1's get while owner 1 is still at A, then move A -> C before B finishes.
        gatedBridge.respond(to: ["id": 201, "owner": 1, "method": "secrets.get", "params": ["name": "github"]]) {
            aReply = $0
            aDone.fulfill()
        }
        gatedBridge.notebookMoved(from: "/n/A.ipynb", to: "/n/C.ipynb")

        bPause.resume()
        await fulfillment(of: [bDone, aDone], timeout: 5)

        XCTAssertEqual(bReply?["result"] as? String, "2")
        XCTAssertEqual(aReply?["result"] as? String, "tok", "queued call settled A -> C and read under C")
        XCTAssertEqual(gated.snapshot()["/n/C.ipynb\0github"], "tok")
    }
}
