#if os(macOS)
import XCTest

/// The prompt before quitting or turning off sharing while other devices
/// use this Mac's notebooks (#1384): reading `remote_connections`, the
/// message, and what happens when the server can't answer.
final class RemoteConnectionGuardTests: XCTestCase {
    private func count(_ json: String) -> Int? {
        RemoteConnectionGuard.remoteConnections(status: Data(json.utf8))
    }

    func testFieldMissingIsNil() {
        XCTAssertNil(count(#"{"started":"2026-12-15T00:00:00Z","connections":3}"#))
        XCTAssertNil(count("{}"))
    }

    func testCounts() {
        XCTAssertEqual(count(#"{"remote_connections":0}"#), 0)
        XCTAssertEqual(count(#"{"version":"0.22.0","remote_connections":1}"#), 1)
        XCTAssertEqual(count(#"{"remote_connections":7}"#), 7)
    }

    func testNonIntegerIsNil() {
        XCTAssertNil(count(#"{"remote_connections":"2"}"#))
        XCTAssertNil(count(#"{"remote_connections":1.5}"#))
        XCTAssertNil(count(#"{"remote_connections":true}"#))
        XCTAssertNil(count(#"{"remote_connections":null}"#))
        XCTAssertNil(count(#"{"remote_connections":-1}"#))
    }

    func testMalformedIsNil() {
        XCTAssertNil(count(""))
        XCTAssertNil(count("not json"))
        XCTAssertNil(count(#"{"remote_connections":2"#))
        XCTAssertNil(count("[1,2]"))
    }

    func testMessage() {
        XCTAssertNil(RemoteConnectionGuard.message(connections: 0))
        XCTAssertNil(RemoteConnectionGuard.message(connections: -1))
        XCTAssertEqual(RemoteConnectionGuard.message(connections: 1), "1 device is using this Mac’s notebooks.")
        XCTAssertEqual(RemoteConnectionGuard.message(connections: 3), "3 devices are using this Mac’s notebooks.")
    }

    func testActionText() {
        XCTAssertEqual(RemoteConnectionGuard.Action.quit.detail, "Quitting disconnects them and stops their kernels.")
        XCTAssertEqual(RemoteConnectionGuard.Action.quit.proceedTitle, "Quit")
        XCTAssertEqual(
            RemoteConnectionGuard.Action.turnOffSharing.detail,
            "Turning off sharing disconnects them and stops their kernels.")
        XCTAssertEqual(RemoteConnectionGuard.Action.turnOffSharing.proceedTitle, "Turn Off")
        XCTAssertEqual(
            RemoteConnectionGuard.Action.changeLogins.detail,
            "Changing who can connect restarts sharing and disconnects them.")
        XCTAssertEqual(RemoteConnectionGuard.Action.changeLogins.proceedTitle, "Restart")
    }

    private let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:8888/")!, token: "t")

    private func reply(status: Int, body: String) -> (URLRequest) async throws -> (Data, URLResponse) {
        { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }

    func testFetchAsksStatusWithShortTimeoutAndToken() async {
        var seen: URLRequest?
        let n = await RemoteConnectionGuard.fetchConnections(from: endpoint) { request in
            seen = request
            return try await self.reply(status: 200, body: #"{"remote_connections":2}"#)(request)
        }
        XCTAssertEqual(n, 2)
        XCTAssertEqual(seen?.url?.path, "/api/status")
        XCTAssertLessThanOrEqual(seen?.timeoutInterval ?? 99, 1)
        XCTAssertEqual(seen?.value(forHTTPHeaderField: "Authorization"), "token t")
    }

    func testFetchGivesNilWhenServerCannotSay() async {
        let old = await RemoteConnectionGuard.fetchConnections(
            from: endpoint, data: reply(status: 200, body: #"{"version":"0.21.0"}"#))
        XCTAssertNil(old)
        let refused = await RemoteConnectionGuard.fetchConnections(
            from: endpoint, data: reply(status: 403, body: #"{"remote_connections":2}"#))
        XCTAssertNil(refused)
        let failed = await RemoteConnectionGuard.fetchConnections(
            from: endpoint, data: { _ in throw URLError(.timedOut) })
        XCTAssertNil(failed)
    }

    private func action(
        wasSharing: Bool, share: Bool, allow: [String] = ["a@x.com"], current: [String] = ["a@x.com"],
        background: Bool = false
    ) -> RemoteConnectionGuard.Action? {
        RemoteConnectionGuard.tailnetAction(
            wasSharing: wasSharing, share: share, allow: allow, currentAllow: current,
            backgroundOwnsTailnet: background)
    }

    func testTailnetActionAsksOnlyWhenSharingRestarts() {
        // Turning sharing on, or no change at all, ends nothing.
        XCTAssertNil(action(wasSharing: false, share: true))
        XCTAssertNil(action(wasSharing: false, share: false, allow: ["b@x.com"]))
        XCTAssertNil(action(wasSharing: true, share: true))
        // Turning it off, or emptying the list (which turns it off).
        XCTAssertEqual(action(wasSharing: true, share: false), .turnOffSharing)
        XCTAssertEqual(action(wasSharing: true, share: true, allow: []), .turnOffSharing)
        // A new login list while sharing stays on restarts the server.
        XCTAssertEqual(action(wasSharing: true, share: true, allow: ["b@x.com"]), .changeLogins)
        // The background server owns tailnet serving: the app restarts nothing.
        XCTAssertNil(action(wasSharing: true, share: false, background: true))
        XCTAssertNil(action(wasSharing: true, share: true, allow: ["b@x.com"], background: true))
    }

    func testEscapeCancels() {
        XCTAssertTrue(RemoteConnectionGuard.escapeCancels(keyCode: 53))
        XCTAssertFalse(RemoteConnectionGuard.escapeCancels(keyCode: 36))  // Return
    }

    @MainActor
    func testConfirmAsksOnlyWhenOthersAreConnected() async {
        var asked: [(String, RemoteConnectionGuard.Action)] = []
        func run(count: Int?, answer: Bool) async -> Bool {
            asked = []
            return await RemoteConnectionGuard.confirm(
                .turnOffSharing, endpoint: endpoint, fetch: { _ in count },
                ask: { message, action in
                    asked.append((message, action))
                    return answer
                })
        }
        var ok = await run(count: nil, answer: false)
        XCTAssertTrue(ok)
        XCTAssertTrue(asked.isEmpty)
        ok = await run(count: 0, answer: false)
        XCTAssertTrue(ok)
        XCTAssertTrue(asked.isEmpty)
        ok = await run(count: 2, answer: false)
        XCTAssertFalse(ok)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.0, "2 devices are using this Mac’s notebooks.")
        XCTAssertEqual(asked.first?.1, .turnOffSharing)
        ok = await run(count: 2, answer: true)
        XCTAssertTrue(ok)
    }

    @MainActor
    func testConfirmGoesAheadWithoutAskingWhenNoServer() async {
        let ok = await RemoteConnectionGuard.confirm(.quit, endpoint: nil)
        XCTAssertTrue(ok)
    }
}
#endif
