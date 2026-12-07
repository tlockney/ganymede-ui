import XCTest

@testable import Ganymede

/// The JupyterHub sign-in's pure logic (#1271). The web view flow is checked
/// by hand (ganymede-ui#1205).
final class HubSignInTests: XCTestCase {
    private func hub(_ url: String, file: StaticString = #filePath, line: UInt = #line) throws -> HubServer {
        try XCTUnwrap(HubServer.parse(url), url, file: file, line: line)
    }

    func testDefaultServer() throws {
        let h = try hub("https://hub.example/user/alice/")
        XCTAssertEqual(h.origin, "https://hub.example")
        XCTAssertEqual(h.prefix, "/")
        XCTAssertEqual(h.user, "alice")
        XCTAssertEqual(h.serverName, "")
    }

    func testNoTrailingSlash() throws {
        XCTAssertEqual(try hub("https://hub.example/user/alice"), try hub("https://hub.example/user/alice/"))
    }

    func testNamedServer() throws {
        let h = try hub("https://hub.example/user/alice/gpu/")
        XCTAssertEqual(h.user, "alice")
        XCTAssertEqual(h.serverName, "gpu")
        XCTAssertEqual(h.prefix, "/")
    }

    func testPrefix() throws {
        let h = try hub("https://example.org/jupyter/user/alice/")
        XCTAssertEqual(h.prefix, "/jupyter/")
        XCTAssertEqual(h.user, "alice")
        XCTAssertEqual(h.serverName, "")
        let named = try hub("https://example.org/a/b/user/alice/gpu")
        XCTAssertEqual(named.prefix, "/a/b/")
        XCTAssertEqual(named.serverName, "gpu")
    }

    func testPortIsKept() throws {
        let h = try hub("http://127.0.0.1:8000/user/alice/")
        XCTAssertEqual(h.origin, "http://127.0.0.1:8000")
    }

    func testSchemeAndHostAreLowercased() throws {
        XCTAssertEqual(try hub("HTTPS://Hub.Example/user/alice/").origin, "https://hub.example")
    }

    func testUserIsDecoded() throws {
        let h = try hub("https://hub.example/user/a%40b.c/")
        XCTAssertEqual(h.user, "a@b.c")
        XCTAssertEqual(h.scope, "access:servers!server=a@b.c/")
    }

    func testUserNamedUser() throws {
        let h = try hub("https://hub.example/user/user/")
        XCTAssertEqual(h.user, "user")
        XCTAssertEqual(h.serverName, "")
    }

    func testServerNamedUser() throws {
        let h = try hub("https://hub.example/user/alice/user/")
        XCTAssertEqual(h.user, "alice")
        XCTAssertEqual(h.serverName, "user")
    }

    func testNotAHubServerURL() {
        for url in [
            "https://hub.example/", "https://host:8888/", "https://hub.example/user/",
            "https://hub.example/user/alice/lab/tree/x", "ftp://hub.example/user/alice/",
            "hub.example/user/alice/", "", "   ", "https://hub.example/lab/tree/x",
        ] {
            XCTAssertNil(HubServer.parse(url), url)
        }
    }

    func testWhitespaceIsTrimmed() throws {
        XCTAssertEqual(try hub("  https://hub.example/user/alice/\n").user, "alice")
    }

    func testQueryAndFragmentAreIgnored() throws {
        XCTAssertEqual(try hub("https://hub.example/user/alice/?token=x"), try hub("https://hub.example/user/alice/"))
        XCTAssertEqual(try hub("https://hub.example/user/alice/#x"), try hub("https://hub.example/user/alice/"))
        XCTAssertEqual(try hub("https://hub.example/user/alice/gpu?token=x").serverName, "gpu")
    }

    func testTokenPageURL() throws {
        XCTAssertEqual(try hub("https://hub.example/user/alice/").tokenPageURL.absoluteString, "https://hub.example/hub/token")
        XCTAssertEqual(
            try hub("https://example.org:8443/jupyter/user/alice/").tokenPageURL.absoluteString,
            "https://example.org:8443/jupyter/hub/token")
    }

    func testScope() throws {
        XCTAssertEqual(try hub("https://hub.example/user/alice/").scope, "access:servers!server=alice/")
        XCTAssertEqual(try hub("https://hub.example/user/alice/gpu/").scope, "access:servers!server=alice/gpu")
    }

    func testIsTokenPage() throws {
        let h = try hub("https://hub.example/user/alice/")
        func url(_ s: String) -> URL { URL(string: s)! }
        XCTAssertTrue(h.isTokenPage(url("https://hub.example/hub/token")))
        XCTAssertTrue(h.isTokenPage(url("https://hub.example/hub/token/")))
        XCTAssertTrue(h.isTokenPage(url("https://HUB.example/hub/token")))
        XCTAssertTrue(h.isTokenPage(url("https://hub.example:443/hub/token")))
        XCTAssertTrue(h.isTokenPage(url("https://hub.example/hub/token?next=%2F")))
        XCTAssertFalse(h.isTokenPage(url("https://other.example/hub/token")))
        XCTAssertFalse(h.isTokenPage(url("https://hub.example:8443/hub/token")))
        XCTAssertFalse(h.isTokenPage(url("http://hub.example/hub/token")))
        XCTAssertFalse(h.isTokenPage(url("https://hub.example/hub/token/x")))
        XCTAssertFalse(h.isTokenPage(url("https://hub.example/hub/tokens")))
        XCTAssertFalse(h.isTokenPage(url("https://hub.example/hub/login")))
        XCTAssertFalse(h.isTokenPage(url("https://hub.example/jupyter/hub/token")))
    }

    func testIsTokenPageWithPrefixAndPort() throws {
        let h = try hub("http://127.0.0.1:8000/jupyter/user/alice/")
        XCTAssertTrue(h.isTokenPage(URL(string: "http://127.0.0.1:8000/jupyter/hub/token")!))
        XCTAssertFalse(h.isTokenPage(URL(string: "http://127.0.0.1:8000/hub/token")!))
        XCTAssertFalse(h.isTokenPage(URL(string: "http://127.0.0.1/jupyter/hub/token")!))
        let plain = try hub("http://hub.example/user/alice/")
        XCTAssertTrue(plain.isTokenPage(URL(string: "http://hub.example:80/hub/token")!))
    }

    func testNote() {
        XCTAssertEqual(HubServer.note(deviceName: "Ada's iPad"), "Ganymede on Ada's iPad")
    }

    func testResultToken() {
        XCTAssertEqual(HubTokenResult.from(["token": "abc"] as [String: Any]), .token("abc"))
    }

    func testResultFailureWithStatusAndMessage() {
        let value: [String: Any] = ["status": NSNumber(value: 403), "message": "no"]
        XCTAssertEqual(HubTokenResult.from(value), .failed(status: 403, message: "no"))
        XCTAssertEqual(HubTokenResult.from(["status": 404.0] as [String: Any]), .failed(status: 404, message: ""))
    }

    func testResultEmptyTokenIsAFailure() {
        XCTAssertEqual(
            HubTokenResult.from(["token": "", "status": 500, "message": "x"] as [String: Any]),
            .failed(status: 500, message: "x"))
    }

    func testResultMessageOnly() {
        XCTAssertEqual(HubTokenResult.from(["message": "offline"] as [String: Any]), .failed(status: nil, message: "offline"))
    }

    func testResultUnexpected() {
        let generic = HubTokenResult.failed(status: nil, message: HubTokenResult.genericMessage)
        XCTAssertEqual(HubTokenResult.from(nil), generic)
        XCTAssertEqual(HubTokenResult.from("token"), generic)
        XCTAssertEqual(HubTokenResult.from([String: Any]()), generic)
        XCTAssertEqual(HubTokenResult.from(["token": 5] as [String: Any]), generic)
        XCTAssertNil(HubTokenResult.token("a").failureText)
    }

    func testFailureText() {
        XCTAssertEqual(
            HubTokenResult.failureText(status: 403, message: "x"),
            "The Hub refused a token for this server. Is it your server, and may you make tokens?")
        XCTAssertEqual(
            HubTokenResult.failureText(status: 404, message: ""),
            "This doesn't look like a JupyterHub (no /hub/api).")
        XCTAssertEqual(HubTokenResult.failureText(status: 500, message: "boom"), "The Hub answered 500: boom")
        XCTAssertEqual(HubTokenResult.failureText(status: 502, message: ""), "The Hub answered 502.")
        XCTAssertEqual(HubTokenResult.failureText(status: nil, message: "offline"), "offline")
        XCTAssertEqual(HubTokenResult.failureText(status: nil, message: ""), HubTokenResult.genericMessage)
        XCTAssertEqual(
            HubTokenResult.failed(status: 403, message: "").failureText,
            HubTokenResult.failureText(status: 403, message: ""))
    }

    func testMintScriptUsesItsArgumentsNotInterpolation() {
        let script = HubServer.mintScript
        XCTAssertTrue(script.contains("prefix + \"hub/api/user\""))
        XCTAssertTrue(script.contains("scopes: [scope]"))
        XCTAssertTrue(script.contains("note: note"))
        XCTAssertFalse(script.contains("expires_in"))
        XCTAssertFalse(script.contains("\\("))
    }
}
