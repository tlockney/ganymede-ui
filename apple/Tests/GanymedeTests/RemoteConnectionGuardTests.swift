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

    @MainActor
    func testConfirmGoesAheadWithoutAskingWhenNoServer() async {
        let ok = await RemoteConnectionGuard.confirm(.quit, endpoint: nil)
        XCTAssertTrue(ok)
    }
}
#endif
