import Foundation
import XCTest

/// Connecting to a machine over an SSH tunnel (#707):
/// discovery parsing, loopback enforcement, token scrubbing, shell escaping,
/// optional remote `ganymede serve` auto-start, exponential-backoff reconnect,
/// teardown ordering, iOS pause/resume lifecycle, `Remote` backwards
/// compatibility, `Place` / `MachineMounts` wiring, and macOS OpenSSH arguments.
final class SSHTunnelTests: XCTestCase {
    // MARK: - Test doubles

    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Value

        init(_ value: Value) {
            storage = value
        }

        func withLock<R>(_ body: (inout Value) -> R) -> R {
            lock.withLock { body(&storage) }
        }

        var value: Value {
            lock.withLock { storage }
        }
    }

    private final class FakeClock: SSHTunnelClock, @unchecked Sendable {
        private let lock = NSLock()
        private var current: Duration = .zero
        private(set) var recordedSleeps: [Duration] = []
        /// When true, `sleep` records the requested duration and advances `current`
        /// immediately; when false, sleeps suspend until `releaseOne()` or cancellation.
        var autoAdvance = true
        private var waiters: [CheckedContinuation<Void, Error>] = []

        func now() -> Duration {
            lock.withLock { current }
        }

        func advance(by delta: Duration) {
            lock.withLock { current += delta }
        }

        func sleep(for duration: Duration) async throws {
            let immediate: Bool = lock.withLock {
                recordedSleeps.append(duration)
                if autoAdvance {
                    current += duration
                    return true
                }
                return false
            }
            if immediate {
                await Task.yield()
                try Task.checkCancellation()
                return
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    lock.withLock {
                        waiters.append(cont)
                    }
                }
            } onCancel: {
                self.cancelWaiters()
            }
        }

        func releaseOne(advancing delta: Duration = .zero) {
            let waiter: CheckedContinuation<Void, Error>? = lock.withLock {
                current += delta
                return waiters.isEmpty ? nil : waiters.removeFirst()
            }
            waiter?.resume()
        }

        private func cancelWaiters() {
            let pending: [CheckedContinuation<Void, Error>] = lock.withLock {
                let all = waiters
                waiters.removeAll()
                return all
            }
            for waiter in pending {
                waiter.resume(throwing: CancellationError())
            }
        }
    }

    private final class FakeSession: SSHTunnelSession, @unchecked Sendable {
        private let lock = NSLock()
        private let execHandler: @Sendable (String) async throws -> SSHTunnelExecResult
        private let forwardHandler: @Sendable (String, Int) async throws -> Int
        private let onCloseHook: (@Sendable () -> Void)?

        private var commands: [String] = []
        private var targets: [(host: String, port: Int)] = []
        private var closes = 0
        private var disconnectHandler: (@Sendable (String?) -> Void)?

        var executedCommands: [String] { lock.withLock { commands } }
        var forwardedTargets: [(host: String, port: Int)] { lock.withLock { targets } }
        var closeCount: Int { lock.withLock { closes } }

        var onDisconnect: (@Sendable (String?) -> Void)? {
            get { lock.withLock { disconnectHandler } }
            set { lock.withLock { disconnectHandler = newValue } }
        }

        init(
            exec: @escaping @Sendable (String) async throws -> SSHTunnelExecResult,
            forward: @escaping @Sendable (String, Int) async throws -> Int,
            onClose: (@Sendable () -> Void)? = nil
        ) {
            self.execHandler = exec
            self.forwardHandler = forward
            self.onCloseHook = onClose
        }

        func exec(_ command: String) async throws -> SSHTunnelExecResult {
            lock.withLock { commands.append(command) }
            return try await execHandler(command)
        }

        func startForward(remoteHost: String, remotePort: Int) async throws -> Int {
            lock.withLock { targets.append((remoteHost, remotePort)) }
            return try await forwardHandler(remoteHost, remotePort)
        }

        func simulateDrop(_ reason: String? = "connection reset by peer") {
            let handler = lock.withLock { disconnectHandler }
            handler?(reason)
        }

        func close() {
            let shouldNotify: Bool = lock.withLock {
                closes += 1
                disconnectHandler = nil
                return closes == 1
            }
            if shouldNotify {
                onCloseHook?()
            }
        }
    }

    private final class FakeConnector: SSHTunnelConnector, @unchecked Sendable {
        private let lock = NSLock()
        private let handler: @Sendable (SSHTunnelConfig, Int) async throws -> any SSHTunnelSession
        private var attempts: [SSHTunnelConfig] = []

        var openAttempts: [SSHTunnelConfig] { lock.withLock { attempts } }

        init(_ handler: @escaping @Sendable (SSHTunnelConfig, Int) async throws -> any SSHTunnelSession) {
            self.handler = handler
        }

        func openSession(config: SSHTunnelConfig) async throws -> any SSHTunnelSession {
            let attempt = lock.withLock { () -> Int in
                attempts.append(config)
                return attempts.count
            }
            return try await handler(config, attempt)
        }
    }

    private final class MemorySecrets: SecretStore {
        var items: [String: String] = [:]
        func get(_ key: String) -> String? { items[key] }
        func set(_ key: String, _ value: String) throws { items[key] = value.isEmpty ? nil : value }
    }

    private static func discoveryOutput(
        infoJSON: String = #"{"version":"0.19.0","runtime_dir":"/home/me/.local/share/jupyter/runtime"}"#,
        servers: [String]
    ) -> String {
        ([infoJSON] + servers).joined(separator: "\n\(SSHTunnelCommands.serverSeparator)\n")
    }

    private static func jpserverJSON(
        url: String = "http://127.0.0.1:8888/",
        hostname: String = "127.0.0.1",
        port: Int = 8888,
        baseURL: String = "/",
        token: String = "tok-secret-123",
        rootDir: String = "/home/me",
        pid: Int = 4242,
        ganymedeVersion: String? = "0.19.0",
        ganymedeApp: Bool = false
    ) -> String {
        var parts = [
            #""url":"\#(url)""#,
            #""hostname":"\#(hostname)""#,
            #""port":\#(port)"#,
            #""secure":false"#,
            #""base_url":"\#(baseURL)""#,
            #""token":"\#(token)""#,
            #""root_dir":"\#(rootDir)""#,
            #""pid":\#(pid)"#,
        ]
        if let ganymedeVersion {
            parts.append(#""ganymede_version":"\#(ganymedeVersion)""#)
        }
        if ganymedeApp {
            parts.append(#""ganymede_app":true"#)
        }
        return "{\(parts.joined(separator: ","))}"
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: - Discovery parsing & security

    func testParsesGanymedeInfoAndJpserverPayload() throws {
        let output = Self.discoveryOutput(servers: [
            Self.jpserverJSON(
                url: "http://127.0.0.1:9123/jupyter/",
                port: 9123,
                baseURL: "/jupyter/",
                token: "super-secret-token",
                rootDir: "/home/alice/work",
                pid: 9001
            ),
        ])
        let discovered = try XCTUnwrap(try SSHTunnelDiscovery.parseDiscoveryOutput(output))
        XCTAssertEqual(discovered.remoteHost, "127.0.0.1")
        XCTAssertEqual(discovered.remotePort, 9123)
        XCTAssertEqual(discovered.basePath, "/jupyter/")
        XCTAssertEqual(discovered.token, "super-secret-token")
        XCTAssertEqual(discovered.rootDir, "/home/alice/work")
        XCTAssertEqual(discovered.pid, 9001)
        // Token must never leak into string descriptions.
        XCTAssertFalse(String(describing: discovered).contains("super-secret-token"))
        XCTAssertFalse(String(reflecting: discovered).contains("super-secret-token"))
    }

    func testParsesDirectServerInGanymedeInfoJSON() throws {
        let direct = #"{"version":"0.19.0","url":"http://[::1]:8899/","port":8899,"token":"ipv6-tok","root_dir":"/srv/nb"}"#
        let discovered = try XCTUnwrap(try SSHTunnelDiscovery.parseDiscoveryOutput(direct))
        XCTAssertEqual(discovered.remoteHost, "::1")
        XCTAssertEqual(discovered.remotePort, 8899)
        XCTAssertEqual(discovered.basePath, "/")
        XCTAssertEqual(discovered.token, "ipv6-tok")
        XCTAssertEqual(discovered.rootDir, "/srv/nb")

        let nested = #"{"version":"0.19.0","server":{"url":"http://localhost:8888/?token=query-tok","port":8888}}"#
        let nestedDiscovered = try XCTUnwrap(try SSHTunnelDiscovery.parseDiscoveryOutput(nested))
        XCTAssertEqual(nestedDiscovered.remoteHost, "127.0.0.1")
        XCTAssertEqual(nestedDiscovered.remotePort, 8888)
        XCTAssertEqual(nestedDiscovered.token, "query-tok")
    }

    func testReturnsNilWhenNoServerIsRunning() throws {
        let infoOnly = #"{"version":"0.19.0","runtime_dir":"/tmp/runtime"}"#
        XCTAssertNil(try SSHTunnelDiscovery.parseDiscoveryOutput(infoOnly))

        // Embedded Mac app info files (`ganymede_app: true`) are skipped.
        let embeddedOnly = Self.discoveryOutput(servers: [
            Self.jpserverJSON(token: "", ganymedeApp: true),
        ])
        XCTAssertNil(try SSHTunnelDiscovery.parseDiscoveryOutput(embeddedOnly))
    }

    func testPrefersGanymedeLoopbackServerOverGenericOrWildcard() throws {
        let jupyter = Self.jpserverJSON(
            url: "http://127.0.0.1:8888/", port: 8888, token: "jup", pid: 9999, ganymedeVersion: nil
        )
        let wildcard = Self.jpserverJSON(
            url: "http://localhost:8889/", hostname: "0.0.0.0", port: 8889, token: "wild", pid: 8888
        )
        let loopback = Self.jpserverJSON(
            url: "http://127.0.0.1:8890/", hostname: "127.0.0.1", port: 8890, token: "gny", pid: 5000
        )
        let output = Self.discoveryOutput(servers: [jupyter, wildcard, loopback])
        let picked = try XCTUnwrap(try SSHTunnelDiscovery.parseDiscoveryOutput(output))
        XCTAssertEqual(picked.remotePort, 8890)
        XCTAssertEqual(picked.token, "gny")
    }

    func testRejectsNonLoopbackAndMalformedDiscoveryOutput() {
        let nonLoopback = Self.discoveryOutput(servers: [
            Self.jpserverJSON(url: "http://10.0.0.5:8888/", hostname: "10.0.0.5", port: 8888, token: "secret"),
        ])
        XCTAssertThrowsError(try SSHTunnelDiscovery.parseDiscoveryOutput(nonLoopback)) { error in
            XCTAssertEqual(error as? SSHTunnelError, .nonLoopbackServer("10.0.0.5"))
            XCTAssertFalse(error.localizedDescription.contains("secret"))
        }

        let wildcardURL = Self.discoveryOutput(servers: [
            Self.jpserverJSON(url: "http://0.0.0.0:8888/", hostname: "0.0.0.0", port: 8888, token: "secret"),
        ])
        XCTAssertThrowsError(try SSHTunnelDiscovery.parseDiscoveryOutput(wildcardURL)) { error in
            XCTAssertEqual(error as? SSHTunnelError, .nonLoopbackServer("0.0.0.0"))
        }

        let httpsServer = Self.discoveryOutput(servers: [
            Self.jpserverJSON(url: "https://127.0.0.1:8888/", port: 8888, token: "secret"),
        ])
        XCTAssertNil(try? SSHTunnelDiscovery.parseDiscoveryOutput(httpsServer))

        let badBaseURL = Self.discoveryOutput(servers: [
            Self.jpserverJSON(url: "http://127.0.0.1:8888/", port: 8888, baseURL: "/a/../b", token: "secret"),
        ])
        XCTAssertNil(try? SSHTunnelDiscovery.parseDiscoveryOutput(badBaseURL))

        XCTAssertThrowsError(try SSHTunnelDiscovery.parseDiscoveryOutput("not json token=leak123")) { error in
            guard case .invalidDiscoveryOutput = error as? SSHTunnelError else {
                return XCTFail("Expected invalidDiscoveryOutput, got \(error)")
            }
            XCTAssertFalse(error.localizedDescription.contains("leak123"))
        }
        XCTAssertThrowsError(try SSHTunnelDiscovery.parseDiscoveryOutput(""))
    }

    func testTokenScrubbingAndEndpointDescriptionNeverLeakTokens() {
        let endpoint = SSHTunnelEndpoint(
            localPort: 51234,
            remoteHost: "127.0.0.1",
            remotePort: 8888,
            basePath: "/",
            token: "my-secret-token-xyz",
            rootDir: "/home/me"
        )
        XCTAssertEqual(endpoint.localURL, "http://127.0.0.1:51234")
        XCTAssertFalse(endpoint.description.contains("my-secret-token-xyz"))
        XCTAssertFalse(endpoint.debugDescription.contains("my-secret-token-xyz"))

        let withPrefix = SSHTunnelEndpoint(
            localPort: 51234,
            remoteHost: "127.0.0.1",
            remotePort: 8888,
            basePath: "/jupyter/",
            token: "my-secret-token-xyz",
            rootDir: nil
        )
        XCTAssertEqual(withPrefix.localURL, "http://127.0.0.1:51234/jupyter")

        let scrubbed = SSHTunnelDiscovery.scrub(
            #"GET http://127.0.0.1:8888/?token=abc999 Authorization: token def888 {"token":"ghi777"} raw=my-secret-token-xyz"#,
            tokens: ["my-secret-token-xyz"]
        )
        XCTAssertFalse(scrubbed.contains("abc999"))
        XCTAssertFalse(scrubbed.contains("def888"))
        XCTAssertFalse(scrubbed.contains("ghi777"))
        XCTAssertFalse(scrubbed.contains("my-secret-token-xyz"))
        XCTAssertTrue(scrubbed.contains("<redacted>"))
    }

    // MARK: - Shell escaping & command construction

    func testStartServerCommandSafelyEscapesStartFolder() throws {
        let plain = try SSHTunnelCommands.startServerCommand(startFolder: nil)
        XCTAssertTrue(plain.hasPrefix("sh -c '"))
        XCTAssertTrue(plain.contains("ganymede serve --ip 127.0.0.1 --port 0"))
        XCTAssertFalse(plain.contains(" _ '"))

        let spaced = try SSHTunnelCommands.startServerCommand(startFolder: "My Notes/2026")
        XCTAssertTrue(spaced.hasSuffix(#" _ 'My Notes/2026'"#))

        // Injection payloads are strictly quoted as a single positional arg `$1`.
        let tricky = try SSHTunnelCommands.startServerCommand(startFolder: "Bob's; $(touch /tmp/pwn) `id`")
        XCTAssertTrue(tricky.hasSuffix(#" _ 'Bob'"'"'s; $(touch /tmp/pwn) `id`'"#))

        // Dot traversal, backslashes, and control characters are rejected.
        for bad in ["../etc", "a/./b", "a\\b", "notes\nrm -rf /", "notes\0bad"] {
            XCTAssertThrowsError(try SSHTunnelCommands.startServerCommand(startFolder: bad), bad)
        }
    }

    // MARK: - Auto-start behavior

    @MainActor
    func testAutoStartDisabledDoesNotLaunchServerWhenNoneRunning() async {
        let clock = FakeClock()
        clock.autoAdvance = false
        var remote = Remote(name: "box", ssh: .init(host: "box", user: "me"), sshTunnel: .init(autoStartServer: false))
        remote.startFolder = "projects"

        let createdSession = Locked<FakeSession?>(nil)
        let connector = FakeConnector { _, _ in
            let session = FakeSession(
                exec: { _ in
                    SSHTunnelExecResult(
                        exitCode: 0,
                        stdout: #"{"version":"0.19.0","runtime_dir":"/home/me/.local/share/jupyter/runtime"}"#,
                        stderr: ""
                    )
                },
                forward: { _, _ in 50001 }
            )
            createdSession.withLock { $0 = session }
            return session
        }

        let manager = SSHTunnelManager(connector: connector, clock: clock)
        manager.sync(remotes: [remote])

        let enteredReconnecting = await waitUntil {
            if case .reconnecting(let attempt, let error) = manager.status(for: remote.id) {
                return attempt == 1 && (error?.contains("No running ganymede serve") == true)
            }
            return false
        }
        XCTAssertTrue(enteredReconnecting)
        XCTAssertNil(manager.endpoint(for: remote.id))
        XCTAssertEqual(createdSession.value?.executedCommands, [SSHTunnelCommands.discoverCommand])
        XCTAssertEqual(createdSession.value?.forwardedTargets.count, 0)
        XCTAssertEqual(createdSession.value?.closeCount, 1)

        manager.stopAll()
    }

    @MainActor
    func testAutoStartLaunchesGanymedeServeWithEscapedStartFolderAndPollsUntilReady() async {
        let clock = FakeClock()
        var remote = Remote(name: "box", ssh: .init(host: "box", user: "me"), sshTunnel: .init(autoStartServer: true))
        remote.startFolder = "Bob's Lab"

        let state = Locked<(discoverCalls: Int, started: Bool, session: FakeSession?)>((0, false, nil))
        let connector = FakeConnector { _, _ in
            let session = FakeSession(
                exec: { cmd in
                    if cmd == SSHTunnelCommands.discoverCommand {
                        let snapshot = state.withLock { s -> (Int, Bool) in
                            s.discoverCalls += 1
                            return (s.discoverCalls, s.started)
                        }
                        if snapshot.1 && snapshot.0 >= 3 {
                            return SSHTunnelExecResult(
                                exitCode: 0,
                                stdout: Self.discoveryOutput(servers: [
                                    Self.jpserverJSON(
                                        url: "http://127.0.0.1:41234/",
                                        port: 41234,
                                        token: "auto-started-tok",
                                        rootDir: "/home/me/Bob's Lab",
                                        pid: 7777
                                    ),
                                ]),
                                stderr: ""
                            )
                        }
                        return SSHTunnelExecResult(
                            exitCode: 0,
                            stdout: #"{"version":"0.19.0","runtime_dir":"/home/me/.local/share/jupyter/runtime"}"#,
                            stderr: ""
                        )
                    }
                    state.withLock { $0.started = true }
                    return SSHTunnelExecResult(exitCode: 0, stdout: "", stderr: "")
                },
                forward: { host, port in
                    XCTAssertEqual(host, "127.0.0.1")
                    XCTAssertEqual(port, 41234)
                    return 55111
                }
            )
            state.withLock { $0.session = session }
            return session
        }

        let manager = SSHTunnelManager(
            connector: connector,
            clock: clock,
            autoStartPollInterval: .milliseconds(250),
            autoStartTimeout: .seconds(5)
        )
        manager.sync(remotes: [remote])

        let connected = await waitUntil {
            manager.status(for: remote.id) == .connected(localPort: 55111)
        }
        XCTAssertTrue(connected)
        let endpoint = manager.endpoint(for: remote.id)
        XCTAssertEqual(endpoint?.localPort, 55111)
        XCTAssertEqual(endpoint?.remotePort, 41234)
        XCTAssertEqual(endpoint?.token, "auto-started-tok")
        // Server was rooted at `/home/me/Bob's Lab`, so effectiveStartFolder avoids double-prefixing.
        XCTAssertNil(manager.effectiveStartFolder(for: remote))

        let expectedStartCmd = try? SSHTunnelCommands.startServerCommand(startFolder: "Bob's Lab")
        let commands = state.value.session?.executedCommands ?? []
        XCTAssertEqual(commands.count, 4)
        XCTAssertEqual(commands[0], SSHTunnelCommands.discoverCommand)
        XCTAssertEqual(commands[1], expectedStartCmd)
        XCTAssertEqual(commands[2], SSHTunnelCommands.discoverCommand)
        XCTAssertEqual(commands[3], SSHTunnelCommands.discoverCommand)

        manager.stopAll()
    }

    @MainActor
    func testAutoStartTimesOutAndReportsMissingGanymedeBinary() async {
        let clock = FakeClock()
        let remote = Remote(name: "box", ssh: .init(host: "box", user: "me"), sshTunnel: .init(autoStartServer: true))

        // Case 1: remote exits 127 (ganymede not found).
        let missingClock = FakeClock()
        missingClock.autoAdvance = false
        let missingConnector = FakeConnector { _, _ in
            FakeSession(
                exec: { _ in SSHTunnelExecResult(exitCode: 127, stdout: "", stderr: "ganymede: not found") },
                forward: { _, _ in 55000 }
            )
        }
        let missingManager = SSHTunnelManager(connector: missingConnector, clock: missingClock)
        missingManager.sync(remotes: [remote])
        let missingReported = await waitUntil {
            if case .reconnecting(_, let error) = missingManager.status(for: remote.id) {
                return error?.contains("ganymede was not found") == true
            }
            return false
        }
        XCTAssertTrue(missingReported)
        missingManager.stopAll()

        // Case 2: auto-start runs, but server never appears before timeout.
        let timeoutConnector = FakeConnector { _, _ in
            FakeSession(
                exec: { cmd in
                    if cmd == SSHTunnelCommands.discoverCommand {
                        return SSHTunnelExecResult(
                            exitCode: 0,
                            stdout: #"{"version":"0.19.0","runtime_dir":"/tmp/runtime"}"#,
                            stderr: ""
                        )
                    }
                    return SSHTunnelExecResult(exitCode: 0, stdout: "", stderr: "")
                },
                forward: { _, _ in 55001 }
            )
        }
        let timeoutManager = SSHTunnelManager(
            connector: timeoutConnector,
            clock: clock,
            autoStartPollInterval: .milliseconds(250),
            autoStartTimeout: .milliseconds(500)
        )
        timeoutManager.sync(remotes: [remote])
        let timedOut = await waitUntil {
            if case .reconnecting(_, let error) = timeoutManager.status(for: remote.id) {
                return error?.contains("did not become ready in time") == true
            }
            return false
        }
        XCTAssertTrue(timedOut)
        timeoutManager.stopAll()
    }

    @MainActor
    func testEffectiveStartFolderPreservedWhenRemoteServerRootIsHome() async {
        let clock = FakeClock()
        var remote = Remote(name: "box", ssh: .init(host: "box", user: "me"), sshTunnel: .init(autoStartServer: false))
        remote.startFolder = "work/notes"

        let connector = FakeConnector { _, _ in
            FakeSession(
                exec: { _ in
                    SSHTunnelExecResult(
                        exitCode: 0,
                        stdout: Self.discoveryOutput(servers: [
                            Self.jpserverJSON(url: "http://127.0.0.1:8888/", port: 8888, token: "t", rootDir: "/home/me"),
                        ]),
                        stderr: ""
                    )
                },
                forward: { _, _ in 52000 }
            )
        }

        let manager = SSHTunnelManager(connector: connector, clock: clock)
        manager.sync(remotes: [remote])
        let connected = await waitUntil { manager.endpoint(for: remote.id) != nil }
        XCTAssertTrue(connected)
        XCTAssertEqual(manager.effectiveStartFolder(for: remote), "work/notes")
        manager.stopAll()
    }

    // MARK: - Exponential backoff, drop recovery, teardown order

    func testBackoffScheduleDoublesAndCapsWithoutOverflow() {
        let delays = (1...8).map { SSHTunnelBackoff.delay(afterFailures: $0) }
        XCTAssertEqual(
            delays,
            [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30), .seconds(30)]
        )
        XCTAssertEqual(SSHTunnelBackoff.delay(afterFailures: 100_000), .seconds(30))
    }

    @MainActor
    func testTunnelDropUnmountsBeforeClosingAndReconnectsWithNewPortAndToken() async {
        let clock = FakeClock()
        clock.autoAdvance = false
        let remote = Remote(name: "lab", ssh: .init(host: "lab", user: "me"), sshTunnel: .init())

        let events = Locked<[String]>([])
        let sessions = Locked<[FakeSession]>([])

        let connector = FakeConnector { _, attempt in
            let remotePort = attempt == 1 ? 8888 : 9999
            let remoteToken = attempt == 1 ? "token-one" : "token-two"
            let localPort = attempt == 1 ? 51001 : 51002
            let session = FakeSession(
                exec: { _ in
                    SSHTunnelExecResult(
                        exitCode: 0,
                        stdout: Self.discoveryOutput(servers: [
                            Self.jpserverJSON(
                                url: "http://127.0.0.1:\(remotePort)/",
                                port: remotePort,
                                token: remoteToken
                            ),
                        ]),
                        stderr: ""
                    )
                },
                forward: { _, _ in localPort },
                onClose: {
                    events.withLock { $0.append("close-\(attempt)") }
                }
            )
            sessions.withLock { $0.append(session) }
            return session
        }

        let manager = SSHTunnelManager(
            connector: connector,
            clock: clock,
            stableResetDuration: .seconds(10)
        )
        var droppedIDs: [UUID] = []
        manager.onEndpointsChanged = {
            let mounted = manager.endpoint(for: remote.id)?.localPort
            events.withLock {
                $0.append(mounted.map { "mount-\($0)" } ?? "unmount")
            }
        }
        manager.onTunnelDropped = { droppedIDs.append($0) }

        manager.sync(remotes: [remote])
        let firstConnected = await waitUntil { manager.endpoint(for: remote.id)?.localPort == 51001 }
        XCTAssertTrue(firstConnected)
        XCTAssertEqual(manager.endpoint(for: remote.id)?.token, "token-one")

        // Stay healthy beyond stableResetDuration, then drop the tunnel.
        clock.advance(by: .seconds(15))
        sessions.value.first?.simulateDrop("broken pipe token=token-one")

        let reconnecting = await waitUntil {
            if case .reconnecting(let attempt, _) = manager.status(for: remote.id) {
                return attempt == 1 && clock.recordedSleeps.count == 1
            }
            return false
        }
        XCTAssertTrue(reconnecting)
        XCTAssertNil(manager.endpoint(for: remote.id))
        XCTAssertEqual(droppedIDs, [remote.id])
        XCTAssertEqual(clock.recordedSleeps, [.seconds(1)])
        // Secret token was scrubbed from the reconnect status error.
        XCTAssertFalse(manager.status(for: remote.id).summary.contains("token-one"))

        // Critical security ordering: unmount happened BEFORE local forward closed!
        XCTAssertEqual(events.value, ["mount-51001", "unmount", "close-1"])

        // Release backoff sleep -> reconnects and picks up new remote port & token.
        clock.releaseOne(advancing: .seconds(1))
        let secondConnected = await waitUntil { manager.endpoint(for: remote.id)?.localPort == 51002 }
        XCTAssertTrue(secondConnected)
        XCTAssertEqual(manager.endpoint(for: remote.id)?.remotePort, 9999)
        XCTAssertEqual(manager.endpoint(for: remote.id)?.token, "token-two")

        // Stop cleanly: unmounts before closing second session and stops retrying.
        manager.stopAll()
        XCTAssertNil(manager.endpoint(for: remote.id))
        XCTAssertEqual(events.value, ["mount-51001", "unmount", "close-1", "mount-51002", "unmount", "close-2"])
    }

    @MainActor
    func testConsecutiveFailuresBackOffAndResetAfterStableRecovery() async {
        let clock = FakeClock()
        clock.autoAdvance = false
        let remote = Remote(name: "flaky", ssh: .init(host: "flaky", user: "me"), sshTunnel: .init())

        let currentSession = Locked<FakeSession?>(nil)
        let connector = FakeConnector { _, attempt in
            if attempt <= 2 {
                throw SSHTunnelError.connectionFailed("network unreachable")
            }
            let session = FakeSession(
                exec: { _ in
                    SSHTunnelExecResult(
                        exitCode: 0,
                        stdout: Self.discoveryOutput(servers: [
                            Self.jpserverJSON(url: "http://127.0.0.1:8888/", port: 8888, token: "ok-\(attempt)"),
                        ]),
                        stderr: ""
                    )
                },
                forward: { _, _ in 53000 + attempt }
            )
            currentSession.withLock { $0 = session }
            return session
        }

        let manager = SSHTunnelManager(
            connector: connector,
            clock: clock,
            stableResetDuration: .seconds(10)
        )
        manager.sync(remotes: [remote])

        // Failure 1 -> 1s backoff.
        let fail1 = await waitUntil { clock.recordedSleeps.count == 1 }
        XCTAssertTrue(fail1)
        XCTAssertEqual(clock.recordedSleeps, [.seconds(1)])
        clock.releaseOne(advancing: .seconds(1))

        // Failure 2 -> 2s backoff.
        let fail2 = await waitUntil { clock.recordedSleeps.count == 2 }
        XCTAssertTrue(fail2)
        XCTAssertEqual(clock.recordedSleeps, [.seconds(1), .seconds(2)])
        clock.releaseOne(advancing: .seconds(2))

        // Attempt 3 succeeds -> stays up >= 10s -> backoff resets!
        let up3 = await waitUntil { manager.endpoint(for: remote.id)?.localPort == 53003 }
        XCTAssertTrue(up3)
        clock.advance(by: .seconds(12))
        currentSession.value?.simulateDrop("dropped after stable run")

        // Next failure after stable recovery starts back at 1s (NOT 4s!).
        let resetBackoff = await waitUntil { clock.recordedSleeps.count == 3 }
        XCTAssertTrue(resetBackoff)
        XCTAssertEqual(clock.recordedSleeps, [.seconds(1), .seconds(2), .seconds(1)])

        // Dropping attempt 4 BEFORE stableResetDuration (flapping) continues backing off to 2s!
        clock.releaseOne(advancing: .seconds(1))
        let up4 = await waitUntil { manager.endpoint(for: remote.id)?.localPort == 53004 }
        XCTAssertTrue(up4)
        clock.advance(by: .seconds(2))
        currentSession.value?.simulateDrop("flapped immediately")

        let flapBackoff = await waitUntil { clock.recordedSleeps.count == 4 }
        XCTAssertTrue(flapBackoff)
        XCTAssertEqual(clock.recordedSleeps, [.seconds(1), .seconds(2), .seconds(1), .seconds(2)])

        manager.stopAll()
    }

    @MainActor
    func testReportUnhealthyReconnectsToRestartedRemoteServer() async {
        let clock = FakeClock()
        let remote = Remote(name: "box", ssh: .init(host: "box", user: "me"), sshTunnel: .init())
        let connector = FakeConnector { _, attempt in
            let port = attempt == 1 ? 8888 : 8899
            return FakeSession(
                exec: { _ in
                    SSHTunnelExecResult(
                        exitCode: 0,
                        stdout: Self.discoveryOutput(servers: [
                            Self.jpserverJSON(url: "http://127.0.0.1:\(port)/", port: port, token: "tok-\(attempt)"),
                        ]),
                        stderr: ""
                    )
                },
                forward: { _, _ in 54000 + attempt }
            )
        }

        let manager = SSHTunnelManager(
            connector: connector,
            clock: clock,
            unhealthyGraceDuration: .seconds(5)
        )
        manager.sync(remotes: [remote])
        let firstUp = await waitUntil { manager.endpoint(for: remote.id)?.remotePort == 8888 }
        XCTAssertTrue(firstUp)

        // Ignored within grace window.
        clock.advance(by: .seconds(2))
        manager.reportUnhealthy(remoteID: remote.id)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(manager.endpoint(for: remote.id)?.remotePort, 8888)

        // Past grace window -> tears down and discovers new remote port & token.
        clock.advance(by: .seconds(6))
        manager.reportUnhealthy(remoteID: remote.id)
        let secondUp = await waitUntil { manager.endpoint(for: remote.id)?.remotePort == 8899 }
        XCTAssertTrue(secondUp)
        XCTAssertEqual(manager.endpoint(for: remote.id)?.token, "tok-2")
        manager.stopAll()
    }

    @MainActor
    func testEditingNonTransportFieldsKeepsLiveTunnelAlive() async {
        let clock = FakeClock()
        var remote = Remote(name: "box", ssh: .init(host: "box", user: "me"), sshTunnel: .init())

        let connector = FakeConnector { _, attempt in
            FakeSession(
                exec: { _ in
                    SSHTunnelExecResult(
                        exitCode: 0,
                        stdout: Self.discoveryOutput(servers: [Self.jpserverJSON(port: 8888, token: "t")]),
                        stderr: ""
                    )
                },
                forward: { _, _ in 56000 + attempt }
            )
        }

        let manager = SSHTunnelManager(connector: connector, clock: clock)
        manager.sync(remotes: [remote])
        let connected = await waitUntil { manager.endpoint(for: remote.id)?.localPort == 56001 }
        XCTAssertTrue(connected)

        // Rename and toggle sharesName/usesDevice -> must NOT tear down the live tunnel.
        remote.name = "Renamed Box"
        remote.sharesName = false
        remote.usesDevice = true
        manager.sync(remotes: [remote])
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(connector.openAttempts.count, 1)
        XCTAssertEqual(manager.endpoint(for: remote.id)?.localPort, 56001)

        // Changing SSH port restarts the tunnel.
        remote.ssh?.port = 2222
        manager.sync(remotes: [remote])
        let restarted = await waitUntil { manager.endpoint(for: remote.id)?.localPort == 56002 }
        XCTAssertTrue(restarted)
        XCTAssertEqual(connector.openAttempts.count, 2)

        manager.stopAll()
    }

    // MARK: - iOS background pause & foreground resume lifecycle

    @MainActor
    func testBackgroundPauseTearsDownAndForegroundResumeReconnects() async {
        let clock = FakeClock()
        let remote = Remote(name: "gpu", ssh: .init(host: "gpu.local", user: "me"), sshTunnel: .init())

        let sessions = Locked<[FakeSession]>([])
        let connector = FakeConnector { _, attempt in
            let session = FakeSession(
                exec: { _ in
                    SSHTunnelExecResult(
                        exitCode: 0,
                        stdout: Self.discoveryOutput(servers: [
                            Self.jpserverJSON(url: "http://127.0.0.1:8888/", port: 8888, token: "tok-\(attempt)"),
                        ]),
                        stderr: ""
                    )
                },
                forward: { _, _ in 57000 + attempt }
            )
            sessions.withLock { $0.append(session) }
            return session
        }

        let manager = SSHTunnelManager(connector: connector, clock: clock)
        manager.sync(remotes: [remote])
        let upBeforeBg = await waitUntil { manager.endpoint(for: remote.id)?.localPort == 57001 }
        XCTAssertTrue(upBeforeBg)

        // App enters background: tears down active forward immediately.
        manager.pauseAll()
        XCTAssertTrue(manager.isPaused)
        XCTAssertNil(manager.endpoint(for: remote.id))
        XCTAssertEqual(manager.status(for: remote.id), .paused)
        XCTAssertEqual(sessions.value.first?.closeCount, 1)

        // Adding another tunneled remote while paused must NOT open a session yet.
        let addedWhilePaused = Remote(name: "mini", ssh: .init(host: "mini.local", user: "me"), sshTunnel: .init())
        manager.sync(remotes: [remote, addedWhilePaused])
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(connector.openAttempts.count, 1)
        XCTAssertEqual(manager.status(for: addedWhilePaused.id), .paused)

        // App returns to foreground: reconnects both tunnels cleanly.
        manager.resumeAll()
        XCTAssertFalse(manager.isPaused)
        let bothConnected = await waitUntil {
            manager.endpoint(for: remote.id) != nil && manager.endpoint(for: addedWhilePaused.id) != nil
        }
        XCTAssertTrue(bothConnected)
        XCTAssertEqual(connector.openAttempts.count, 3)

        manager.stopAll()
    }

    // MARK: - Remote Codable, Place, and MachineMounts wiring

    func testRemoteCodableBackwardsCompatibilityAndSSHTunnelRoundTrip() throws {
        // Legacy JSON with no `sshTunnel` key decodes cleanly with tunnel off.
        let legacyJSON = """
        [{"id":"D1A0E1C8-9B54-4A11-9DA3-2F3B8C1E0002","name":"box","serverURL":"","ssh":{"host":"box","user":"me","port":2222}}]
        """
        let decoded = try XCTUnwrap(JSONDecoder().decode([Remote].self, from: Data(legacyJSON.utf8)).first)
        XCTAssertNil(decoded.sshTunnel)
        XCTAssertFalse(decoded.usesSSHTunnel)
        XCTAssertFalse(decoded.hasServer)
        XCTAssertFalse(decoded.hasMachine)
        XCTAssertNil(Place(remote: decoded))

        // SSH-tunneled remote round-trips through RemoteStore cleanly.
        let suite = "SSHTunnelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RemoteStore(defaults: defaults, secrets: MemorySecrets())

        var tunneled = Remote(
            name: "cloud",
            ssh: .init(host: "cloud.example", user: "alice", port: 2222),
            sharesName: false,
            usesDevice: true,
            startFolder: "notebooks",
            sshTunnel: .init(autoStartServer: true)
        )
        XCTAssertTrue(tunneled.isValid)
        XCTAssertTrue(tunneled.usesSSHTunnel)
        XCTAssertTrue(tunneled.hasMachine)
        XCTAssertFalse(tunneled.hasServer)

        try store.save([tunneled], kernels: nil)
        let loaded = store.load()
        XCTAssertEqual(loaded.remotes, [tunneled])
        XCTAssertEqual(loaded.remotes.first?.sshTunnel?.autoStartServer, true)
        // Token is never stored in keychain for an SSH-tunneled remote.
        XCTAssertEqual(store.token(for: tunneled.id), "")

        // Validation rejects unsafe SSH host/user/tunnel combinations.
        XCTAssertFalse(Remote(sshTunnel: .init()).isValid)
        XCTAssertFalse(Remote(ssh: .init(host: "-oProxyCommand=evil"), sshTunnel: .init()).isValid)
        XCTAssertFalse(Remote(ssh: .init(host: "box;id"), sshTunnel: .init()).isValid)
        XCTAssertFalse(Remote(ssh: .init(host: "box", user: "-evil"), sshTunnel: .init()).isValid)
        XCTAssertFalse(Remote(ssh: .init(host: "box", user: "me;id"), sshTunnel: .init()).isValid)
        tunneled.startFolder = "../escape"
        XCTAssertFalse(tunneled.isValid)
    }

    func testPlaceCapabilitiesAndMachineMountsWiringForSSHTunnel() {
        let tunneled = Remote(
            name: "cloud",
            ssh: .init(host: "cloud.example", user: "me"),
            sharesName: false,
            usesDevice: true,
            startFolder: "work",
            sshTunnel: .init(autoStartServer: true)
        )
        let sshOnly = Remote(name: "shell", ssh: .init(host: "shell.example", user: "me"))
        let direct = Remote(name: "mini", serverURL: "http://mini:8888")
        let remotes = [tunneled, sshOnly, direct]

        // Place & switcher include tunneled + direct, exclude plain SSH-only.
        let tunneledPlace = Place(remote: tunneled)
        XCTAssertEqual(tunneledPlace, .machine(tunneled.id.uuidString))
        XCTAssertNil(Place(remote: sshOnly))
        let entries = Places.entries(remotes: remotes, thisDevice: "This Mac", mounting: true)
        XCTAssertEqual(entries.map(\.title), ["This Mac", "cloud", "mini"])

        // KernelLocations ("Run kernels on") keeps direct server URLs only.
        let locations = KernelLocations(remotes: remotes, selected: tunneled.id)
        XCTAssertEqual(locations.choices.map(\.id), [nil, direct.id])
        XCTAssertNil(locations.selected)

        // Machine settings & capabilities work identically for SSH-tunneled machines.
        XCTAssertFalse(Remote.sharesName(for: .machine(tunneled.id.uuidString), in: remotes))
        XCTAssertTrue(Remote.usesDevice(for: .machine(tunneled.id.uuidString), in: remotes))
        XCTAssertEqual(Remote.startFolder(for: .machine(tunneled.id.uuidString), in: remotes), "work")
        XCTAssertFalse(Place.machine(tunneled.id.uuidString).allows(.deviceLedger))
        XCTAssertFalse(Place.machine(tunneled.id.uuidString).allows(.appLinks))
        XCTAssertFalse(Place.machine(tunneled.id.uuidString).allows(.kernelLocation))
        XCTAssertTrue(
            Place.machine(tunneled.id.uuidString).allows(
                .deviceRemote, PlaceSettings(sharesName: false, usesDevice: true)
            )
        )
        XCTAssertEqual(
            Place.machine(tunneled.id.uuidString).terminalTarget(
                notebook: "a/nb.ipynb", fallbackFolder: "", remotes: remotes
            ),
            .server(tunneled.id, folder: "a")
        )

        // ThisMacServers never treats an SSH-tunneled remote as This Mac even if serverURL was loopback.
        let dualLoopback = Remote(
            name: "dual",
            serverURL: "http://127.0.0.1:8888",
            ssh: .init(host: "remote.example", user: "me"),
            sshTunnel: .init()
        )
        let localServer = ThisMacServer(
            pid: 123,
            url: URL(string: "http://127.0.0.1:8888/")!,
            token: "tok",
            root: URL(fileURLWithPath: "/tmp", isDirectory: true),
            version: "0.19.0"
        )
        let thisMac = ThisMacServers([localServer], remotes: [dualLoopback], token: { _ in "tok" })
        XCTAssertTrue(thisMac.isEmpty)
        XCTAssertNil(thisMac.failure(for: .machine(dualLoopback.id.uuidString)))

        // MachineMounts.wanted mounts tunneled machine only while its endpoint is active.
        let disconnectedWanted = MachineMounts.wanted(
            remotes: remotes,
            directToken: { _ in "direct-tok" },
            tunnelEndpoint: { _ in nil }
        )
        XCTAssertNil(disconnectedWanted[tunneled.id.uuidString])
        XCTAssertEqual(disconnectedWanted[direct.id.uuidString]?.url, "http://mini:8888")

        let ep1 = SSHTunnelEndpoint(
            localPort: 59001, remoteHost: "127.0.0.1", remotePort: 8888, basePath: "/", token: "ssh-tok-1", rootDir: nil
        )
        let connectedWanted = MachineMounts.wanted(
            remotes: remotes,
            directToken: { _ in "direct-tok" },
            tunnelEndpoint: { $0 == tunneled.id ? ep1 : nil }
        )
        XCTAssertEqual(connectedWanted[tunneled.id.uuidString]?.url, "http://127.0.0.1:59001")
        XCTAssertEqual(connectedWanted[tunneled.id.uuidString]?.token, "ssh-tok-1")

        let initialDiff = MachineMounts.changes(mounted: [:], wanted: connectedWanted)
        XCTAssertTrue(initialDiff.remounted.contains(tunneled.id.uuidString))

        // Dropping the tunnel removes the mount so open notebooks show "Reconnecting…".
        let mountedMap = [
            tunneled.id.uuidString: "http://127.0.0.1:59001|ssh-tok-1",
            direct.id.uuidString: "http://mini:8888|direct-tok",
        ]
        let dropDiff = MachineMounts.changes(mounted: mountedMap, wanted: disconnectedWanted)
        XCTAssertEqual(dropDiff.removed, [tunneled.id.uuidString])
        XCTAssertEqual(dropDiff.remounted, [])
    }

    // MARK: - macOS OpenSSH argument & loopback port binding tests

    #if os(macOS)
    func testMacSSHArgumentsBindLoopbackOnlyAndEnforceSafetyOptions() throws {
        let config = SSHTunnelConfig(
            remoteID: UUID(),
            host: "gpu.internal",
            user: "alice",
            port: 2222,
            autoStartServer: true
        )
        let sock = "/tmp/gny-test.sock"

        let master = try MacSSHTunnelConnector.masterArguments(config: config, controlPath: sock)
        XCTAssertTrue(master.contains("-M"))
        XCTAssertTrue(master.contains("-N"))
        XCTAssertTrue(master.contains("BatchMode=yes"))
        XCTAssertTrue(master.contains("ControlMaster=yes"))
        XCTAssertTrue(master.contains("ControlPersist=no"))
        XCTAssertTrue(master.contains("ExitOnForwardFailure=yes"))
        XCTAssertTrue(master.contains("ServerAliveInterval=15"))
        XCTAssertEqual(Array(master.suffix(6)), ["-p", "2222", "-l", "alice", "--", "gpu.internal"])

        let fwd4 = try MacSSHTunnelConnector.forwardArguments(
            config: config, controlPath: sock, localPort: 54321, remoteHost: "localhost", remotePort: 8888
        )
        XCTAssertTrue(fwd4.contains("-O"))
        XCTAssertTrue(fwd4.contains("forward"))
        XCTAssertTrue(fwd4.contains("127.0.0.1:54321:127.0.0.1:8888"))
        XCTAssertFalse(fwd4.contains { $0.contains("0.0.0.0") })

        let fwd6 = try MacSSHTunnelConnector.forwardArguments(
            config: config, controlPath: sock, localPort: 54321, remoteHost: "::1", remotePort: 8888
        )
        XCTAssertTrue(fwd6.contains("127.0.0.1:54321:[::1]:8888"))

        // Rejects non-loopback remote targets and bad ports.
        XCTAssertThrowsError(
            try MacSSHTunnelConnector.forwardArguments(
                config: config, controlPath: sock, localPort: 54321, remoteHost: "192.168.1.5", remotePort: 8888
            )
        )
        XCTAssertThrowsError(
            try MacSSHTunnelConnector.forwardArguments(
                config: config, controlPath: sock, localPort: 0, remoteHost: "127.0.0.1", remotePort: 8888
            )
        )

        // Rejects unsafe host/user arguments.
        let badHost = SSHTunnelConfig(remoteID: UUID(), host: "-oProxyCommand=id", user: "alice")
        XCTAssertThrowsError(try MacSSHTunnelConnector.masterArguments(config: badHost, controlPath: sock))
        let badUser = SSHTunnelConfig(remoteID: UUID(), host: "box", user: "-oProxyCommand=id")
        XCTAssertThrowsError(try MacSSHTunnelConnector.masterArguments(config: badUser, controlPath: sock))
    }

    func testMacAllocateLoopbackPortAndControlSocketPath() throws {
        let port = try MacSSHTunnelConnector.allocateLoopbackPort()
        XCTAssertTrue((1...65535).contains(port))

        let sockPath = try MacSSHTunnelConnector.makeControlSocketPath(remoteID: UUID())
        XCTAssertLessThanOrEqual(sockPath.utf8.count, 100)
        let dir = URL(fileURLWithPath: sockPath).deletingLastPathComponent().path
        let attrs = try FileManager.default.attributesOfItem(atPath: dir)
        let perms = attrs[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o700)
    }
    #endif
}
