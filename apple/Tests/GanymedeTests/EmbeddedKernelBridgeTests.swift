#if os(macOS)
import Darwin
import Foundation
import Security
import ServiceManagement
import XCTest

/// Unit and loopback-socket integration tests for the Phase 3 authenticated App
/// Group Unix socket bridge (`EmbeddedKernelBridge.swift`, #1093):
/// - `sun_path`-safe deterministic socket path resolution
/// - Same-UID + same-Team-ID + `GanymedeMenuBar` code-signature peer verification
///   (and unsigned-build fail-closed behavior)
/// - Bounded JSON-lines wire framing and token non-exposure
/// - Real temp Unix socket server/client round-trip (mode `0600`, in-app kernel
///   filtering, `interrupt`/`restart`/`shutDown`, socket unlink cleanup, and
///   graceful behavior when `Ganymede.app` is not running)
/// - `MenuBarController` + `MenuBarMenuBuilder` integration for
///   `Ganymede App (Embedded)` under **Other Servers (N)**
final class EmbeddedKernelBridgeTests: XCTestCase {
    private var shortTempDir: URL!

    override func setUpWithError() throws {
        // Use `/tmp` so temp socket paths comfortably fit macOS's 103-byte
        // `sun_path` limit even when `NSTemporaryDirectory()` is long.
        let name = "gny-br-\(UInt32.random(in: 10000...99999))"
        shortTempDir = URL(fileURLWithPath: "/tmp/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: shortTempDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    override func tearDownWithError() throws {
        if let shortTempDir {
            try? FileManager.default.removeItem(at: shortTempDir)
        }
    }

    // MARK: Fakes

    private struct FakeError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private final class FakePeerVerifier: EmbeddedBridgePeerVerifier, @unchecked Sendable {
        var isEnabled: Bool
        var result: Result<Void, EmbeddedBridgePeerRejection>
        private let lock = NSLock()
        private var _calls = 0
        var calls: Int { lock.withLock { _calls } }

        init(isEnabled: Bool = true, result: Result<Void, EmbeddedBridgePeerRejection> = .success(())) {
            self.isEnabled = isEnabled
            self.result = result
        }

        func verifyPeer(fileDescriptor fd: Int32) -> Result<Void, EmbeddedBridgePeerRejection> {
            lock.withLock { _calls += 1 }
            return result
        }
    }

    private final class FakeBridgeClient: EmbeddedKernelBridgeClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _payload: EmbeddedBridgeListPayload?
        private var _fetchCalls = 0
        private var _actions: [(MenuBarKernelAction, String)] = []
        private var _actionError: Error?
        var onPerform: ((MenuBarKernelAction, String) -> Void)?

        init(payload: EmbeddedBridgeListPayload? = nil) {
            self._payload = payload
        }

        var payload: EmbeddedBridgeListPayload? {
            get { lock.withLock { _payload } }
            set { lock.withLock { _payload = newValue } }
        }
        var fetchCalls: Int { lock.withLock { _fetchCalls } }
        var actions: [(MenuBarKernelAction, String)] { lock.withLock { _actions } }
        var actionError: Error? {
            get { lock.withLock { _actionError } }
            set { lock.withLock { _actionError = newValue } }
        }

        func fetchEmbedded() async -> EmbeddedBridgeListPayload? {
            lock.withLock {
                _fetchCalls += 1
                return _payload
            }
        }

        func perform(_ action: MenuBarKernelAction, kernelID: String) async throws {
            let err: Error? = lock.withLock {
                _actions.append((action, kernelID))
                return _actionError
            }
            if let err { throw err }
            onPerform?(action, kernelID)
        }
    }

    private final class FakeService: BackgroundServerService, @unchecked Sendable {
        var status: SMAppService.Status = .notRegistered
        func register() throws {}
        func unregister() throws {}
        func openLoginItemsSettings() {}
    }

    // MARK: Path resolution & App Group lookup

    func testSocketPathSelectionRespectsSunPathLimitAndAppGroupContainer() {
        // Unsigned / missing / bare-bundle-ID App Group returns nil.
        XCTAssertNil(EmbeddedKernelBridgePath.appGroupContainerURL(
            infoDictionary: ["GanymedeAppGroup": "com.ganymede-server.Ganymede"],
            bundleIdentifier: "com.ganymede-server.Ganymede",
            containerLookup: { _ in URL(fileURLWithPath: "/tmp/unused") }
        ))
        XCTAssertNil(EmbeddedKernelBridgePath.appGroupContainerURL(
            infoDictionary: ["GanymedeAppGroup": ""],
            bundleIdentifier: "com.ganymede-server.Ganymede",
            containerLookup: { _ in URL(fileURLWithPath: "/tmp/unused") }
        ))
        let validContainer = EmbeddedKernelBridgePath.appGroupContainerURL(
            infoDictionary: ["GanymedeAppGroup": "TEAM123456.com.ganymede-server.Ganymede"],
            bundleIdentifier: "com.ganymede-server.Ganymede",
            containerLookup: { URL(fileURLWithPath: "/Users/alice/Library/Group Containers/\($0)", isDirectory: true) }
        )
        XCTAssertEqual(
            validContainer?.path,
            "/Users/alice/Library/Group Containers/TEAM123456.com.ganymede-server.Ganymede"
        )

        // Short username (alice): preferred filename fits inside 103-byte sun_path.
        let shortURL = EmbeddedKernelBridgePath.socketURL(
            containerURL: validContainer,
            fallbackDirectory: URL(fileURLWithPath: "/Users/alice/Library/Jupyter/runtime", isDirectory: true)
        )
        XCTAssertEqual(shortURL?.lastPathComponent, EmbeddedKernelBridgePath.preferredFileName)
        XCTAssertLessThanOrEqual(shortURL?.path.utf8.count ?? 999, EmbeddedKernelBridgePath.maxSunPathBytes)

        // 8-character username (e.g. tlockney): preferred filename is 105 bytes (> 103),
        // so deterministic fallback uses compact `bridge.sock` inside the App Group container.
        let mediumContainer = URL(
            fileURLWithPath: "/Users/tlockney/Library/Group Containers/TEAM123456.com.ganymede-server.Ganymede",
            isDirectory: true
        )
        let mediumURL = EmbeddedKernelBridgePath.socketURL(
            containerURL: mediumContainer,
            fallbackDirectory: URL(fileURLWithPath: "/Users/tlockney/Library/Jupyter/runtime", isDirectory: true)
        )
        XCTAssertEqual(mediumURL?.deletingLastPathComponent().path, mediumContainer.path)
        XCTAssertEqual(mediumURL?.lastPathComponent, EmbeddedKernelBridgePath.compactFileName)
        XCTAssertLessThanOrEqual(mediumURL?.path.utf8.count ?? 999, EmbeddedKernelBridgePath.maxSunPathBytes)

        // Very long username where even compact container path exceeds 103 bytes -> falls back to runtime dir.
        let longContainer = URL(
            fileURLWithPath: "/Users/very_long_username_here/Library/Group Containers/TEAM123456.com.ganymede-server.Ganymede",
            isDirectory: true
        )
        let runtimeDir = URL(fileURLWithPath: "/Users/very_long_username_here/Library/Jupyter/runtime", isDirectory: true)
        let fallbackURL = EmbeddedKernelBridgePath.socketURL(
            containerURL: longContainer,
            fallbackDirectory: runtimeDir
        )
        XCTAssertEqual(fallbackURL?.deletingLastPathComponent().path, runtimeDir.path)
        XCTAssertLessThanOrEqual(fallbackURL?.path.utf8.count ?? 999, EmbeddedKernelBridgePath.maxSunPathBytes)

        // Both directories too long -> returns nil rather than truncating sun_path.
        let hugeDir = URL(fileURLWithPath: "/" + String(repeating: "a", count: 120), isDirectory: true)
        XCTAssertNil(EmbeddedKernelBridgePath.socketURL(containerURL: hugeDir, fallbackDirectory: hugeDir))
    }

    private final class LockedBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Value
        init(_ value: Value) { storage = value }
        var value: Value {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
        func update(_ body: (inout Value) -> Void) {
            lock.withLock { body(&storage) }
        }
    }

    private func assertPeerResult(
        _ result: Result<Void, EmbeddedBridgePeerRejection>,
        equals expectedRejection: EmbeddedBridgePeerRejection?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch (result, expectedRejection) {
        case (.success, nil):
            break
        case (.failure(let actual), let expected?):
            XCTAssertEqual(actual, expected, file: file, line: line)
        case (.success, let expected?):
            XCTFail("Expected rejection \(expected), got success", file: file, line: line)
        case (.failure(let actual), nil):
            XCTFail("Expected success, got rejection \(actual)", file: file, line: line)
        }
    }

    // MARK: Peer verification (unsigned, wrong UID, wrong bundle ID, wrong Team ID)

    func testPeerVerifierRejectsUnsignedWrongUIDWrongBundleWrongTeamAndAcceptsMatch() {
        // Unsigned / ad-hoc host -> disabled and fails closed.
        let unsignedVerifier = CodeSignatureBridgePeerVerifier(
            expectedUID: 501,
            expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
            expectedTeamIdentifier: nil,
            readPeerUID: { _ in 501 },
            validatePeerCode: { _, _ in errSecSuccess }
        )
        XCTAssertFalse(unsignedVerifier.isEnabled)
        assertPeerResult(unsignedVerifier.verifyPeer(fileDescriptor: 0), equals: .unsignedHost)

        // Requirement-injection characters fail closed.
        let injectedVerifier = CodeSignatureBridgePeerVerifier(
            expectedUID: 501,
            expectedBundleIdentifier: "com.evil\" or true",
            expectedTeamIdentifier: "TEAM123456",
            readPeerUID: { _ in 501 },
            validatePeerCode: { _, _ in errSecSuccess }
        )
        XCTAssertFalse(injectedVerifier.isEnabled)
        assertPeerResult(injectedVerifier.verifyPeer(fileDescriptor: 0), equals: .unsignedHost)

        // Wrong UID is rejected before touching Security.framework.
        let codeValidationCalled = LockedBox(false)
        let wrongUIDVerifier = CodeSignatureBridgePeerVerifier(
            expectedUID: 501,
            expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
            expectedTeamIdentifier: "TEAM123456",
            readPeerUID: { _ in 502 },
            validatePeerCode: { _, _ in
                codeValidationCalled.value = true
                return errSecSuccess
            }
        )
        XCTAssertTrue(wrongUIDVerifier.isEnabled)
        assertPeerResult(
            wrongUIDVerifier.verifyPeer(fileDescriptor: 0),
            equals: .wrongUID(expected: 501, actual: 502)
        )
        XCTAssertFalse(codeValidationCalled.value)

        // Unavailable peer UID fails closed.
        let missingUIDVerifier = CodeSignatureBridgePeerVerifier(
            expectedUID: 501,
            expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
            expectedTeamIdentifier: "TEAM123456",
            readPeerUID: { _ in nil },
            validatePeerCode: { _, _ in errSecSuccess }
        )
        assertPeerResult(
            missingUIDVerifier.verifyPeer(fileDescriptor: 0),
            equals: .peerIdentityUnavailable
        )

        // Code-signature failure (e.g. wrong bundle ID or wrong Team ID) rejects with OSStatus.
        let capturedRequirement = LockedBox<String?>(nil)
        let untrustedVerifier = CodeSignatureBridgePeerVerifier(
            expectedUID: 501,
            expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
            expectedTeamIdentifier: "TEAM123456",
            readPeerUID: { _ in 501 },
            validatePeerCode: { _, req in
                capturedRequirement.value = req
                return errSecCSReqFailed
            }
        )
        assertPeerResult(
            untrustedVerifier.verifyPeer(fileDescriptor: 0),
            equals: .untrustedPeerSignature(errSecCSReqFailed)
        )
        XCTAssertEqual(
            capturedRequirement.value,
            "identifier \"com.ganymede-server.Ganymede.MenuBar\" and anchor apple generic and certificate leaf[subject.OU] = \"TEAM123456\""
        )

        // Matching UID + valid code signature succeeds.
        let matchingVerifier = CodeSignatureBridgePeerVerifier(
            expectedUID: 501,
            expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
            expectedTeamIdentifier: "TEAM123456",
            readPeerUID: { _ in 501 },
            validatePeerCode: { _, _ in errSecSuccess }
        )
        assertPeerResult(matchingVerifier.verifyPeer(fileDescriptor: 0), equals: nil)

        // Pure credential policy checks wrong UID, wrong Team ID, wrong bundle ID, and match.
        assertPeerResult(
            EmbeddedBridgePeerPolicy.evaluate(
                peer: EmbeddedBridgePeerCredentials(
                    uid: 502, bundleIdentifier: MenuBarAgent.bundleIdentifier, teamIdentifier: "TEAM123456"
                ),
                expectedUID: 501,
                expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
                expectedTeamIdentifier: "TEAM123456"
            ),
            equals: .wrongUID(expected: 501, actual: 502)
        )
        assertPeerResult(
            EmbeddedBridgePeerPolicy.evaluate(
                peer: EmbeddedBridgePeerCredentials(
                    uid: 501, bundleIdentifier: MenuBarAgent.bundleIdentifier, teamIdentifier: "OTHER99999"
                ),
                expectedUID: 501,
                expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
                expectedTeamIdentifier: "TEAM123456"
            ),
            equals: .wrongTeamIdentifier(expected: "TEAM123456", actual: "OTHER99999")
        )
        assertPeerResult(
            EmbeddedBridgePeerPolicy.evaluate(
                peer: EmbeddedBridgePeerCredentials(
                    uid: 501, bundleIdentifier: "com.other.Helper", teamIdentifier: "TEAM123456"
                ),
                expectedUID: 501,
                expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
                expectedTeamIdentifier: "TEAM123456"
            ),
            equals: .wrongBundleIdentifier(expected: MenuBarAgent.bundleIdentifier, actual: "com.other.Helper")
        )
        assertPeerResult(
            EmbeddedBridgePeerPolicy.evaluate(
                peer: EmbeddedBridgePeerCredentials(
                    uid: 501, bundleIdentifier: MenuBarAgent.bundleIdentifier, teamIdentifier: "TEAM123456"
                ),
                expectedUID: 501,
                expectedBundleIdentifier: MenuBarAgent.bundleIdentifier,
                expectedTeamIdentifier: "TEAM123456"
            ),
            equals: nil
        )
    }

    // MARK: Codec framing

    func testCodecFramingRoundTripOversizeAndInvalidRequests() throws {
        // List and all three kernel actions round-trip cleanly.
        for req: EmbeddedBridgeRequest in [
            .list,
            .action(action: .interrupt, kernelID: "k-1"),
            .action(action: .restart, kernelID: "k-2"),
            .action(action: .shutDown, kernelID: "k-3"),
        ] {
            let line = try EmbeddedBridgeCodec.encodeRequest(req)
            XCTAssertEqual(line.last, UInt8(ascii: "\n"))
            let decoded = try EmbeddedBridgeCodec.decodeRequest(line.dropLast())
            XCTAssertEqual(decoded, req)
        }

        // Invalid kernel IDs fail on both encode and decode.
        for badID in ["", "..", ".", "a/b", String(repeating: "x", count: 129)] {
            XCTAssertThrowsError(try EmbeddedBridgeCodec.encodeRequest(.action(action: .interrupt, kernelID: badID)))
            let raw = Data("{\"op\":\"action\",\"action\":\"interrupt\",\"kernel_id\":\"\(badID)\"}".utf8)
            XCTAssertThrowsError(try EmbeddedBridgeCodec.decodeRequest(raw))
        }

        // Unknown op, unknown action, invalid JSON, and oversize frames are rejected.
        XCTAssertThrowsError(try EmbeddedBridgeCodec.decodeRequest(Data("{\"op\":\"token\"}".utf8)))
        XCTAssertThrowsError(try EmbeddedBridgeCodec.decodeRequest(
            Data("{\"op\":\"action\",\"action\":\"kill\",\"kernel_id\":\"k1\"}".utf8)
        ))
        XCTAssertThrowsError(try EmbeddedBridgeCodec.decodeRequest(Data("not-json".utf8)))
        let oversized = Data(repeating: UInt8(ascii: "a"), count: EmbeddedBridgeCodec.maxLineBytes + 1)
        XCTAssertThrowsError(try EmbeddedBridgeCodec.decodeRequest(oversized)) { err in
            XCTAssertEqual(err as? EmbeddedBridgeError, .frameTooLarge(maxBytes: EmbeddedBridgeCodec.maxLineBytes))
        }
        XCTAssertThrowsError(try EmbeddedBridgeCodec.decodeResponse(oversized)) { err in
            XCTAssertEqual(err as? EmbeddedBridgeError, .frameTooLarge(maxBytes: EmbeddedBridgeCodec.maxLineBytes))
        }
    }

    // MARK: Real Unix socket integration (server + client + loopback handler)

    func testUnixSocketBridgeEndToEndInAppFilteringActionsNoTokenLeakAndCleanup() async throws {
        let socketURL = shortTempDir.appendingPathComponent("bridge.sock")
        let embeddedSecret = "embedded-session-token-never-on-wire"
        let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:41234/")!, token: embeddedSecret)

        // Unsigned verifier refuses to start and leaves no socket behind.
        let disabledVerifier = FakePeerVerifier(isEnabled: false, result: .failure(.unsignedHost))
        let dummyHandler = EmbeddedLoopbackBridgeHandler(
            endpoint: endpoint, rootDir: "/Users/me", version: "0.20.0", pid: 4321
        )
        let disabledServer = EmbeddedKernelBridgeServer(
            socketURL: socketURL, peerVerifier: disabledVerifier, handler: dummyHandler
        )
        XCTAssertThrowsError(try disabledServer.start()) { err in
            XCTAssertEqual(err as? EmbeddedBridgeError, .bridgeDisabled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))

        // Record HTTP actions dispatched internally inside Ganymede.app.
        final class ActionRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var requests: [(method: String, path: String, auth: String?)] = []
            func record(_ req: URLRequest) {
                lock.withLock {
                    requests.append((
                        req.httpMethod ?? "",
                        req.url?.path ?? "",
                        req.value(forHTTPHeaderField: "Authorization")
                    ))
                }
            }
        }
        let recorder = ActionRecorder()

        let sessionsJSON = Data("""
        [
          {"id":"s1","path":"notes/orbits.ipynb","kernel":{"id":"k-py","name":"python3","execution_state":"busy"}},
          {"id":"s2","path":"notes/web.ipynb","kernel":{"id":"k-ts","name":"cdp-browser","execution_state":"idle"}}
        ]
        """.utf8)
        let kernelsJSON = Data("""
        [
          {"id":"k-py","name":"python3","execution_state":"busy"},
          {"id":"k-ts","name":"cdp-browser","execution_state":"idle"},
          {"id":"k-node","name":"cdp-node","execution_state":"idle"}
        ]
        """.utf8)
        let kernelspecsJSON = Data("""
        {
          "kernelspecs": {
            "python3": {"name":"python3","spec":{"argv":["/usr/bin/python3"],"display_name":"Python 3"}},
            "cdp-node": {"name":"cdp-node","spec":{"argv":["/usr/local/bin/cdp-kernel"],"display_name":"TypeScript (Node)"}},
            "cdp-browser": {"name":"cdp-browser","spec":{"argv":[],"display_name":"TypeScript (cdp-kernel, in app)"}}
          }
        }
        """.utf8)

        let handler = EmbeddedLoopbackBridgeHandler(
            endpoint: endpoint,
            rootDir: "/Users/me",
            version: "0.20.0",
            pid: 4321,
            loadKernels: { ep in
                try await MenuBarController.loadKernels(from: [ep]) { req in
                    let path = req.url?.path ?? ""
                    if path.hasSuffix("/api/sessions") { return (sessionsJSON, 200) }
                    if path.hasSuffix("/api/kernels") { return (kernelsJSON, 200) }
                    if path.hasSuffix("/api/kernelspecs") { return (kernelspecsJSON, 200) }
                    return (Data(), 404)
                }
            },
            loadExecutions: { _ in .unsupported },
            sendAction: { req in
                recorder.record(req)
            }
        )

        let verifier = FakePeerVerifier(isEnabled: true, result: .success(()))
        let server = EmbeddedKernelBridgeServer(
            socketURL: socketURL, peerVerifier: verifier, handler: handler
        )
        try server.start()
        defer { server.stop() }

        // Socket exists, is a Unix socket, mode 0600, and no staging subdir remains.
        var st = stat()
        XCTAssertEqual(lstat(socketURL.path, &st), 0)
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        let entries = try FileManager.default.contentsOfDirectory(atPath: shortTempDir.path)
        XCTAssertEqual(entries, ["bridge.sock"])

        // Authorized client fetches kernels: cdp-browser is excluded, OS kernels remain,
        // and the embedded session token NEVER appears in the encoded wire payload.
        let client = UnixSocketEmbeddedBridgeClient(socketURLProvider: { socketURL })
        let fetched = await client.fetchEmbedded()
        let payload = try XCTUnwrap(fetched)
        XCTAssertEqual(payload.pid, 4321)
        XCTAssertEqual(payload.rootDir, "/Users/me")
        XCTAssertEqual(payload.version, "0.20.0")
        XCTAssertEqual(payload.kernels.map(\.id), ["k-node", "k-py"])
        let wireBytes = try EmbeddedBridgeCodec.encodeResponse(EmbeddedBridgeResponse(ok: true, list: payload))
        let wireText = String(decoding: wireBytes, as: UTF8.self)
        XCTAssertFalse(wireText.contains(embeddedSecret), "embedded token must never cross the bridge")

        // All three kernel actions route internally with Ganymede.app's token header.
        try await client.perform(.interrupt, kernelID: "k-py")
        try await client.perform(.restart, kernelID: "k-py")
        try await client.perform(.shutDown, kernelID: "k-node")
        XCTAssertEqual(recorder.requests.count, 3)
        XCTAssertEqual(recorder.requests[0].method, "POST")
        XCTAssertEqual(recorder.requests[0].path, "/api/kernels/k-py/interrupt")
        XCTAssertEqual(recorder.requests[0].auth, "token \(embeddedSecret)")
        XCTAssertEqual(recorder.requests[1].method, "POST")
        XCTAssertEqual(recorder.requests[1].path, "/api/kernels/k-py/restart")
        XCTAssertEqual(recorder.requests[2].method, "DELETE")
        XCTAssertEqual(recorder.requests[2].path, "/api/kernels/k-node")

        // Rejected peer (wrong UID or untrusted signature) gets closed with no data returned.
        verifier.result = .failure(.untrustedPeerSignature(errSecCSReqFailed))
        let rejectedFetch = await client.fetchEmbedded()
        XCTAssertNil(rejectedFetch)
        do {
            try await client.perform(.interrupt, kernelID: "k-py")
            XCTFail("rejected peer must not succeed on perform")
        } catch {
            // Expected I/O close without processing action.
        }
        XCTAssertEqual(recorder.requests.count, 3, "rejected peer must not invoke handler")

        // Socket cleanup on stop removes the file; subsequent fetch gracefully returns nil.
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))
        let afterStop = await client.fetchEmbedded()
        XCTAssertNil(afterStop)
    }

    func testClientRejectsInsecureSocketPermissionsAndSymlink() throws {
        // Symlinked socket is rejected by client before connect().
        let target = shortTempDir.appendingPathComponent("real.sock")
        let link = shortTempDir.appendingPathComponent("link.sock")
        try Data().write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try UnixSocketEmbeddedBridgeClient.roundTrip(.list, socketURL: link)) { err in
            XCTAssertEqual(err as? EmbeddedBridgeError, .insecureSocket)
        }

        // World-writable parent directory is rejected.
        let worldWritable = shortTempDir.appendingPathComponent("open", isDirectory: true)
        try FileManager.default.createDirectory(at: worldWritable, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(worldWritable.path, 0o777), 0)
        let badSocket = worldWritable.appendingPathComponent("bridge.sock")
        XCTAssertThrowsError(try UnixSocketEmbeddedBridgeClient.roundTrip(.list, socketURL: badSocket)) { err in
            XCTAssertEqual(err as? EmbeddedBridgeError, .insecureDirectory)
        }
    }

    // MARK: MenuBarController & MenuBarMenuBuilder integration

    @MainActor
    func testEmbeddedServerAppearsUnderOtherServersOnlyWithOSKernelsAndRoutesActions() async throws {
        let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)
        let bridge = FakeBridgeClient(payload: EmbeddedBridgeListPayload(
            pid: 7777,
            rootDir: home.path,
            version: "0.20.0",
            kernels: [],
            executions: nil
        ))
        let httpActions = LockedBox(0)
        let signalsSent = LockedBox(0)
        let controller = MenuBarController(
            service: FakeService(),
            fetchKernels: { _ in [] },
            fetchExecutions: { _ in .unsupported },
            performAction: { _ in httpActions.update { $0 += 1 } },
            sendSignal: { _ in signalsSent.update { $0 += 1 } },
            verifyListening: { _, _, _ in true },
            embeddedBridge: bridge
        )

        // 1. Ganymede.app not running -> bridge is not queried.
        await controller.refresh(discovery: MenuBarDiscoveryResult(), includeEmbedded: false)
        XCTAssertEqual(bridge.fetchCalls, 0)
        XCTAssertTrue(controller.otherServers.isEmpty)

        // 2. Ganymede.app running with 0 non-in-app kernels -> omitted from Other Servers.
        await controller.refresh(discovery: MenuBarDiscoveryResult(), includeEmbedded: true)
        XCTAssertEqual(bridge.fetchCalls, 1)
        XCTAssertTrue(controller.otherServers.isEmpty)

        // 3. Ganymede.app running with 1 OS kernel -> shown as "Ganymede App (Embedded)" with canStop == false.
        bridge.payload = EmbeddedBridgeListPayload(
            pid: 7777,
            rootDir: home.path,
            version: "0.20.0",
            kernels: [
                EmbeddedBridgeKernel(
                    id: "emb-k1", name: "python3", notebook: "work",
                    sessionPath: "notes/work.ipynb", state: "busy"
                ),
            ],
            executions: nil
        )
        await controller.refresh(discovery: MenuBarDiscoveryResult(), includeEmbedded: true)
        XCTAssertEqual(controller.otherServers.count, 1)
        let embeddedInstance = try XCTUnwrap(controller.otherServers.first)
        XCTAssertEqual(embeddedInstance.server.kind, .embeddedApp)
        XCTAssertEqual(embeddedInstance.server.token, "")
        XCTAssertFalse(embeddedInstance.canStop)
        XCTAssertEqual(embeddedInstance.summaryLabel(homeDirectory: home), "Ganymede App (Embedded) · 1 kernel")
        XCTAssertEqual(embeddedInstance.server.subtitle(homeDirectory: home), "Ganymede.app · v0.20.0")

        // Menu tree includes Other Servers (1) -> Ganymede App (Embedded) -> kernel submenu,
        // and omits both Stop Server and Open in Browser.
        let snapshot = controller.snapshot(
            backgroundRunning: false,
            embeddedRunning: false,
            embeddedError: nil,
            mcpMode: .off,
            tailnetShare: false,
            tailnetURL: nil,
            tailnetError: nil
        )
        XCTAssertEqual(snapshot.iconState, .stoppedWithOtherServers)
        let items = MenuBarMenuBuilder.build(from: MenuBarPresentation(
            snapshot: snapshot,
            primaryServer: nil,
            isMainAppRunning: true,
            isServerTransitioning: false,
            homeDirectory: home
        ))
        XCTAssertTrue(items.contains(.header("Other Servers (1)")))
        let embeddedMenu = items.first {
            if case .submenu(let title, _) = $0 { return title == "Ganymede App (Embedded) · 1 kernel" }
            return false
        }
        guard case .submenu(_, let subItems) = embeddedMenu else {
            return XCTFail("expected Ganymede App (Embedded) submenu")
        }
        XCTAssertTrue(subItems.contains(.info("Ganymede.app · v0.20.0")))
        XCTAssertFalse(subItems.contains {
            if case .action(let title, _, _) = $0 {
                return title == "Stop Server" || title == "Open in Browser"
            }
            return false
        })

        // 4. stopServer refuses .embeddedApp without signaling any PID.
        await controller.stopServer(embeddedInstance.server, homeDirectory: home)
        XCTAssertEqual(signalsSent.value, 0)
        XCTAssertNotNil(controller.actionError)

        // 5. Kernel action routes through the bridge (never HTTP) and removes the
        // embedded entry once its last kernel shuts down.
        let kernel = try XCTUnwrap(embeddedInstance.kernels.first)
        bridge.onPerform = { [weak bridge] action, _ in
            if action == .shutDown {
                bridge?.payload?.kernels = []
            }
        }
        await controller.perform(.interrupt, on: kernel)
        XCTAssertNil(controller.actionError)
        XCTAssertEqual(httpActions.value, 0)
        XCTAssertEqual(bridge.actions.count, 1)
        XCTAssertEqual(bridge.actions[0].0, .interrupt)
        XCTAssertEqual(bridge.actions[0].1, "emb-k1")
        XCTAssertEqual(controller.otherServers.count, 1)

        await controller.perform(.shutDown, on: kernel)
        XCTAssertNil(controller.actionError)
        XCTAssertEqual(bridge.actions.count, 2)
        XCTAssertEqual(bridge.actions[1].0, .shutDown)
        XCTAssertTrue(controller.otherServers.isEmpty, "embedded server should disappear once 0 kernels remain")

        // 6. Bridge action errors surface cleanly in actionError.
        bridge.actionError = FakeError(message: "kernel already dead")
        await controller.perform(.restart, on: kernel)
        XCTAssertEqual(controller.actionError, "Couldn’t restart work: kernel already dead")
    }
}
#endif
