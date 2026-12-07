import XCTest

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
            "https://hub.example/user/alice/lab", "https://hub.example/user/alice/tree",
            "https://hub.example/user/alice/api/", "https://hub.example/user/alice/terminals/1",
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

    func testUserNamedUserWithServer() throws {
        let h = try hub("https://hub.example/user/user/gpu/")
        XCTAssertEqual(h.user, "user")
        XCTAssertEqual(h.serverName, "gpu")
        XCTAssertEqual(h.prefix, "/")
    }

    func testPageNamesAreNotServers() {
        for name in ["lab", "tree", "notebooks", "doc", "edit", "api", "terminals", "files", "view", "consoles"] {
            XCTAssertNil(HubServer.parse("https://hub.example/user/alice/\(name)"), name)
            XCTAssertNil(HubServer.parse("https://hub.example/user/alice/\(name)/"), name)
        }
    }

    func testIPv6() throws {
        let h = try hub("http://[::1]:8000/user/alice/")
        XCTAssertEqual(h.origin, "http://[::1]:8000")
        XCTAssertEqual(h.prefix, "/")
        XCTAssertEqual(h.user, "alice")
        XCTAssertEqual(h.tokenPageURL.absoluteString, "http://[::1]:8000/hub/token")
        XCTAssertTrue(h.isTokenPage(URL(string: "http://[::1]:8000/hub/token")!))
        XCTAssertTrue(h.isTokenPage(URL(string: "http://[::1]:8000/hub/token/")!))
        XCTAssertFalse(h.isTokenPage(URL(string: "http://[::1]:8001/hub/token")!))
        XCTAssertFalse(h.isTokenPage(URL(string: "http://[::2]:8000/hub/token")!))
        XCTAssertEqual(try hub("https://[2001:DB8::1]/jupyter/user/alice/").origin, "https://[2001:db8::1]")
    }

    func testResultScopeNotHonoured() {
        let value: [String: Any] = ["status": NSNumber(value: 0), "message": "This Hub can't limit a token to one server."]
        XCTAssertEqual(
            HubTokenResult.from(value),
            .failed(status: 0, message: "This Hub can't limit a token to one server."))
        XCTAssertEqual(
            HubTokenResult.failureText(status: 0, message: "This Hub can't limit a token to one server."),
            "This Hub can't limit a token to one server.")
        XCTAssertEqual(HubTokenResult.failureText(status: 0, message: ""), HubTokenResult.genericMessage)
    }

    func testMintScriptUsesItsArgumentsNotInterpolation() {
        let script = HubServer.mintScript
        XCTAssertTrue(script.contains("prefix + \"hub/api/user\""))
        XCTAssertTrue(script.contains("scopes: [scope]"))
        XCTAssertTrue(script.contains("note: note"))
        XCTAssertFalse(script.contains("expires_in"))
        XCTAssertFalse(script.contains("\\("))
    }

    func testMintScriptTakesBackAFullAccountToken() {
        let script = HubServer.mintScript
        XCTAssertTrue(script.contains("made.scopes.includes(scope)"))
        XCTAssertTrue(script.contains("method: \"DELETE\""))
        XCTAssertTrue(script.contains("status: 0"))
    }

    // MARK: The editor's button and caption

    func testSignInTarget() {
        let url = "https://hub.example/user/alice/"
        XCTAssertEqual(
            HubServer.signInTarget(serverURL: url, usesDirectServer: true, passwordSelected: false),
            HubServer.parse(url))
        XCTAssertNotNil(HubServer.signInTarget(serverURL: url, usesDirectServer: true, passwordSelected: false))
        XCTAssertNil(HubServer.signInTarget(serverURL: url, usesDirectServer: true, passwordSelected: true))
        XCTAssertNil(HubServer.signInTarget(serverURL: url, usesDirectServer: false, passwordSelected: false))
        XCTAssertNil(
            HubServer.signInTarget(serverURL: "https://hub.example/", usesDirectServer: true, passwordSelected: false))
    }

    func testSignedInCaption() {
        let url = "https://hub.example/user/alice/"
        func shows(token: String = "t", minted: String? = "t", signedIn: String? = url, current: String = url) -> Bool {
            HubServer.showsSignedInCaption(token: token, mintedToken: minted, signedInURL: signedIn, currentURL: current)
        }
        XCTAssertTrue(shows())
        XCTAssertTrue(shows(current: "https://HUB.example/user/alice"))
        XCTAssertFalse(shows(token: "typed"))
        XCTAssertFalse(shows(token: ""))
        XCTAssertFalse(shows(minted: nil))
        XCTAssertFalse(shows(token: "", minted: ""))
        XCTAssertFalse(shows(signedIn: nil))
        XCTAssertFalse(shows(current: "https://hub.example/user/bob/"))
    }

    // MARK: HubSignInState

    private let ok = HubTokenResult.token("secret")

    func testSecondPageFinishedWhileMintingStartsNone() {
        var state = HubSignInState()
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertEqual(state.phase, .minting)
        XCTAssertFalse(state.pageFinished(isTokenPage: true))
        XCTAssertEqual(state.generation, 1)
    }

    func testOtherPageShowsSignInButNotWhileMinting() {
        var state = HubSignInState()
        XCTAssertFalse(state.pageFinished(isTokenPage: false))
        XCTAssertEqual(state.phase, .signingIn)
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertFalse(state.pageFinished(isTokenPage: false))
        XCTAssertEqual(state.phase, .minting)
    }

    func testResultAfterCancelIsDropped() {
        var state = HubSignInState()
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        state.cancel()
        XCTAssertNil(state.mintFinished(ok, generation: 1))
        XCTAssertFalse(state.pageFinished(isTokenPage: true))
    }

    func testTokenIsHandedOverOnce() {
        var state = HubSignInState()
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertEqual(state.mintFinished(ok, generation: 1), "secret")
        XCTAssertNil(state.mintFinished(ok, generation: 1))
        XCTAssertFalse(state.pageFinished(isTokenPage: true))
    }

    func testFailedMintShowsItsTextAndAllowsRetry() {
        var state = HubSignInState()
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertNil(state.mintFinished(.failed(status: 403, message: ""), generation: 1))
        XCTAssertEqual(state.phase, .failed(HubTokenResult.failureText(status: 403, message: "")))
        XCTAssertFalse(state.minting)
        XCTAssertTrue(state.retry())
        XCTAssertEqual(state.phase, .loading)
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertEqual(state.generation, 2)
        XCTAssertEqual(state.mintFinished(ok, generation: 2), "secret")
    }

    func testCancelledNavigationIsNotAnError() {
        var state = HubSignInState()
        state.loadFailed(cancelled: true, description: "cancelled")
        XCTAssertEqual(state.phase, .loading)
        state.loadFailed(cancelled: false, description: "offline")
        XCTAssertEqual(state.phase, .failed("offline"))
    }

    func testLoadFailureWhileMintingIsIgnored() {
        var state = HubSignInState()
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        state.loadFailed(cancelled: false, description: "offline")
        XCTAssertEqual(state.phase, .minting)
    }

    func testRetryAfterCloseDoesNothing() {
        var state = HubSignInState()
        state.cancel()
        XCTAssertFalse(state.retry())
    }

    func testTimeoutWhileMintingFailsAndAllowsRetry() {
        var state = HubSignInState()
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertTrue(state.timedOut(generation: 1))
        XCTAssertEqual(state.phase, .failed("The Hub didn't answer. Try Again, or paste a token."))
        XCTAssertFalse(state.minting)
        // The late answer of the timed out mint is dropped.
        XCTAssertNil(state.mintFinished(ok, generation: 1))
        XCTAssertTrue(state.retry())
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertEqual(state.mintFinished(ok, generation: 2), "secret")
    }

    func testTimeoutAfterTheResultIsIgnored() {
        var state = HubSignInState()
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertNil(state.mintFinished(.failed(status: 500, message: "x"), generation: 1))
        XCTAssertFalse(state.timedOut(generation: 1))
        XCTAssertEqual(state.phase, .failed("The Hub answered 500: x"))
        var done = HubSignInState()
        XCTAssertTrue(done.pageFinished(isTokenPage: true))
        XCTAssertEqual(done.mintFinished(ok, generation: 1), "secret")
        XCTAssertFalse(done.timedOut(generation: 1))
    }

    func testOldTimerDoesNotFailANewerMint() {
        var state = HubSignInState()
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertNil(state.mintFinished(.failed(status: 500, message: ""), generation: 1))
        XCTAssertTrue(state.retry())
        XCTAssertTrue(state.pageFinished(isTokenPage: true))
        XCTAssertFalse(state.timedOut(generation: 1))
        XCTAssertEqual(state.phase, .minting)
        XCTAssertTrue(state.timedOut(generation: 2))
    }
}
