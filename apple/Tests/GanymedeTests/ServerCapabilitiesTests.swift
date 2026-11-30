import Foundation
import XCTest

/// Capability probing, transport hygiene, presentation formatting, and
/// `RemoteCapabilitiesStore` lifecycle for Ganymede vs standard `jupyter_server`
/// connected machines (#706), matching `src/lib/server-capabilities.test.ts`.
final class ServerCapabilitiesTests: XCTestCase {
    private final class RecordedRequests: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [URLRequest] = []

        func append(_ request: URLRequest) {
            lock.withLock { items.append(request) }
        }

        var all: [URLRequest] {
            lock.withLock { items }
        }

        var paths: [String] {
            all.compactMap { $0.url?.path }
        }
    }

    private func response(
        for request: URLRequest,
        status: Int,
        body: Data = Data(),
        headers: [String: String]? = nil
    ) -> (Data, URLResponse) {
        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (body, http)
    }

    private func jsonResponse(
        for request: URLRequest,
        status: Int = 200,
        json: String
    ) -> (Data, URLResponse) {
        response(
            for: request,
            status: status,
            body: Data(json.utf8),
            headers: ["Content-Type": "application/json"]
        )
    }

    private func notFound(for request: URLRequest) -> (Data, URLResponse) {
        jsonResponse(for: request, status: 404, json: #"{"message":"Not Found","reason":null}"#)
    }

    // MARK: - Mount URL detection

    func testIsMountedBaseURLRecognizesMachineMountsAndIgnoresDirectOrInvalidPaths() {
        XCTAssertTrue(ServerCapabilities.isMountedBaseURL(URL(string: "http://127.0.0.1:8123/machines/mini-1/")!))
        XCTAssertTrue(ServerCapabilities.isMountedBaseURL(URL(string: "http://127.0.0.1:8123/machines/mini-1")!))
        XCTAssertTrue(ServerCapabilities.isMountedBaseURL(
            URL(string: "https://host.local/machines/3f2b8c1e-aaaa-4bbb-8ccc-0123456789ab/")!
        ))
        XCTAssertFalse(ServerCapabilities.isMountedBaseURL(URL(string: "http://127.0.0.1:8888/")!))
        XCTAssertFalse(ServerCapabilities.isMountedBaseURL(URL(string: "http://127.0.0.1:8888/lab/")!))
        XCTAssertFalse(ServerCapabilities.isMountedBaseURL(URL(string: "https://hub.example/user/alice/")!))
        XCTAssertFalse(ServerCapabilities.isMountedBaseURL(URL(string: "http://127.0.0.1:8123/machines/")!))
        XCTAssertFalse(ServerCapabilities.isMountedBaseURL(URL(string: "http://127.0.0.1:8123/machines/mini-1/sub/")!))
        XCTAssertFalse(ServerCapabilities.isMountedBaseURL(URL(string: "http://127.0.0.1:8123/machines/a.b/")!))
    }

    // MARK: - Probe classification

    func testIdentifiesCurrentGanymedeWithOnlyTwoCleanGETRequests() async {
        let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:8888/")!, token: "tok")
        let recorded = RecordedRequests()

        let caps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            recorded.append(request)
            switch request.url?.path {
            case "/api/collaboration/rooms":
                return self.jsonResponse(for: request, json: #"{"rooms":[]}"#)
            case "/api/metrics/v1":
                return self.jsonResponse(for: request, json: #"{"rss":1024,"limits":{},"cpu_percent":0}"#)
            default:
                return self.notFound(for: request)
            }
        }

        XCTAssertEqual(caps, ServerCapabilities(
            serverKind: .ganymede,
            roomsList: true,
            collaboration: true,
            resourceUsage: true
        ))
        XCTAssertTrue(recorded.all.allSatisfy { $0.httpMethod == "GET" })
        XCTAssertEqual(recorded.paths.sorted(), ["/api/collaboration/rooms", "/api/metrics/v1"])
    }

    func testIdentifiesStockJupyterWithoutExtensionsViaReadOnlyGETs() async {
        let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:8888/")!, token: "tok")
        let recorded = RecordedRequests()

        let caps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            recorded.append(request)
            return self.notFound(for: request)
        }

        XCTAssertEqual(caps, ServerCapabilities(
            serverKind: .jupyter,
            roomsList: false,
            collaboration: false,
            resourceUsage: false
        ))
        XCTAssertTrue(recorded.all.allSatisfy { $0.httpMethod == "GET" })
        XCTAssertEqual(
            Set(recorded.paths),
            Set(["/api/collaboration/rooms", "/api/metrics/v1", "/api/collaboration/session/_probe"])
        )
        XCTAssertFalse(recorded.paths.contains("/api/notebooks/run"))
    }

    func testIdentifiesStockJupyterWithCollaborationExtension() async {
        let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:8888/")!, token: "tok")
        let recorded = RecordedRequests()

        let caps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            recorded.append(request)
            if request.url?.path == "/api/collaboration/session/_probe" {
                return self.response(for: request, status: 405, body: Data("Method Not Allowed".utf8))
            }
            return self.notFound(for: request)
        }

        XCTAssertEqual(caps, ServerCapabilities(
            serverKind: .jupyter,
            roomsList: false,
            collaboration: true,
            resourceUsage: false
        ))
        XCTAssertTrue(recorded.all.allSatisfy { $0.httpMethod == "GET" })
        XCTAssertTrue(recorded.paths.contains("/api/notebooks/run"))
    }

    func testIdentifiesStockJupyterWithCollaborationAndResourceUsage() async {
        let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:8888/")!, token: "tok")

        let caps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            switch request.url?.path {
            case "/api/collaboration/session/_probe":
                return self.response(for: request, status: 405)
            case "/api/metrics/v1":
                return self.jsonResponse(for: request, json: #"{"rss":4096,"limits":{"memory":{"rss":0}}}"#)
            default:
                return self.notFound(for: request)
            }
        }

        XCTAssertEqual(caps, ServerCapabilities(
            serverKind: .jupyter,
            roomsList: false,
            collaboration: true,
            resourceUsage: true
        ))
    }

    func testIdentifiesOlderGanymedeLackingRoomsList() async {
        let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:8888/")!, token: "tok")

        let caps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            switch request.url?.path {
            case "/api/collaboration/session/_probe", "/api/notebooks/run":
                return self.response(for: request, status: 405)
            case "/api/metrics/v1":
                return self.jsonResponse(for: request, json: #"{"rss":2048}"#)
            default:
                return self.notFound(for: request)
            }
        }

        XCTAssertEqual(caps, ServerCapabilities(
            serverKind: .ganymede,
            roomsList: false,
            collaboration: true,
            resourceUsage: true
        ))
    }

    func testSkipsMetricsThroughMachineMountAndDetectsServerKind() async {
        let ganymedeMount = ServerEndpoint(base: URL(string: "http://127.0.0.1:8123/machines/m1/")!, token: "app-tok")
        let ganymedeSeen = RecordedRequests()
        let ganymedeCaps = await ServerCapabilities.probe(endpoint: ganymedeMount) { request in
            ganymedeSeen.append(request)
            if request.url?.path == "/machines/m1/api/collaboration/rooms" {
                return self.jsonResponse(for: request, json: #"{"rooms":[]}"#)
            }
            return self.notFound(for: request)
        }
        XCTAssertEqual(ganymedeCaps, ServerCapabilities(
            serverKind: .ganymede,
            roomsList: true,
            collaboration: true,
            resourceUsage: nil
        ))
        XCTAssertEqual(ganymedeSeen.paths, ["/machines/m1/api/collaboration/rooms"])

        let jupyterMount = ServerEndpoint(base: URL(string: "http://127.0.0.1:8123/machines/m2/")!, token: "app-tok")
        let jupyterSeen = RecordedRequests()
        let jupyterCaps = await ServerCapabilities.probe(endpoint: jupyterMount) { request in
            jupyterSeen.append(request)
            return self.notFound(for: request)
        }
        XCTAssertEqual(jupyterCaps, ServerCapabilities(
            serverKind: .jupyter,
            roomsList: false,
            collaboration: false,
            resourceUsage: nil
        ))
        XCTAssertEqual(jupyterSeen.paths, [
            "/machines/m2/api/collaboration/rooms",
            "/machines/m2/api/collaboration/session/_probe",
        ])
    }

    func testUnmountedMachine404StaysUnknownNotStockJupyter() async {
        let mount = ServerEndpoint(base: URL(string: "http://127.0.0.1:8123/machines/m1/")!, token: "app-tok")
        let caps = await ServerCapabilities.probe(endpoint: mount) { request in
            self.jsonResponse(for: request, status: 404, json: #"{"message":"No machine m1 is mounted"}"#)
        }
        XCTAssertEqual(caps, .unknown)
    }

    // MARK: - Custom base paths, SSH tunnels, and auth headers

    func testHonorsCustomBasePathsSSHTunnelEndpointsAndAuthHeaders() async throws {
        // Custom base path without trailing slash + non-empty token.
        let custom = try XCTUnwrap(ServerEndpoint(string: "https://jupyter.example/custom/base", token: "secret-123"))
        let customSeen = RecordedRequests()
        let customCaps = await ServerCapabilities.probe(endpoint: custom) { request in
            customSeen.append(request)
            if request.url?.path == "/custom/base/api/collaboration/rooms" {
                return self.jsonResponse(for: request, json: #"{"rooms":[]}"#)
            }
            if request.url?.path == "/custom/base/api/metrics/v1" {
                return self.jsonResponse(for: request, json: #"{"rss":512}"#)
            }
            return self.notFound(for: request)
        }
        XCTAssertEqual(customCaps.serverKind, .ganymede)
        XCTAssertEqual(
            customSeen.paths.sorted(),
            ["/custom/base/api/collaboration/rooms", "/custom/base/api/metrics/v1"]
        )
        for req in customSeen.all {
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "token secret-123")
            XCTAssertEqual(req.value(forHTTPHeaderField: ServerEndpoint.clientHeader.name), ServerEndpoint.clientHeader.value)
            XCTAssertEqual(req.timeoutInterval, ServerCapabilities.probeTimeoutSeconds)
            XCTAssertFalse(req.httpShouldHandleCookies)
            XCTAssertEqual(req.cachePolicy, .reloadIgnoringLocalCacheData)
        }

        // SSH tunnel endpoint with custom base path and no token (e.g. auth disabled / tailnet).
        let tunnel = SSHTunnelEndpoint(
            localPort: 54321,
            remoteHost: "127.0.0.1",
            remotePort: 8888,
            basePath: "/lab/",
            token: ""
        )
        let tunnelEndpoint = try XCTUnwrap(ServerEndpoint(string: tunnel.localURL, token: tunnel.token))
        let tunnelSeen = RecordedRequests()
        let tunnelCaps = await ServerCapabilities.probe(endpoint: tunnelEndpoint) { request in
            tunnelSeen.append(request)
            return self.notFound(for: request)
        }
        XCTAssertEqual(tunnelCaps.serverKind, .jupyter)
        XCTAssertEqual(
            Set(tunnelSeen.paths),
            Set(["/lab/api/collaboration/rooms", "/lab/api/metrics/v1", "/lab/api/collaboration/session/_probe"])
        )
        for req in tunnelSeen.all {
            XCTAssertEqual(req.url?.host, "127.0.0.1")
            XCTAssertEqual(req.url?.port, 54321)
            XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(req.value(forHTTPHeaderField: ServerEndpoint.clientHeader.name), ServerEndpoint.clientHeader.value)
        }
    }

    // MARK: - Error, auth, redirect, and unexpected response handling

    func testNon2xxAuthErrorsNetworkErrorsAndUnexpectedBodiesStayUnknown() async {
        let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:8888/")!, token: "tok")

        let netCaps = await ServerCapabilities.probe(endpoint: endpoint) { _ in
            throw URLError(.cannotConnectToHost)
        }
        XCTAssertEqual(netCaps, .unknown)

        for status in [302, 401, 403, 500, 502] {
            let caps = await ServerCapabilities.probe(endpoint: endpoint) { request in
                self.response(for: request, status: status, body: Data("err".utf8))
            }
            XCTAssertEqual(caps, .unknown, "status \(status) must stay unknown")
        }

        // 200 HTML SPA fallback on rooms & metrics stays indeterminate.
        let htmlCaps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            self.response(
                for: request,
                status: 200,
                body: Data("<html>login</html>".utf8),
                headers: ["Content-Type": "text/html"]
            )
        }
        XCTAssertEqual(htmlCaps, .unknown)

        // JSON boolean `"rss": true` must NOT pass numeric check (Swift NSNumber pitfall).
        let boolRssCaps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            switch request.url?.path {
            case "/api/collaboration/rooms":
                return self.jsonResponse(for: request, json: #"{"rooms":[]}"#)
            case "/api/metrics/v1":
                return self.jsonResponse(for: request, json: #"{"rss":true}"#)
            default:
                return self.notFound(for: request)
            }
        }
        XCTAssertEqual(boolRssCaps, ServerCapabilities(
            serverKind: .ganymede,
            roomsList: true,
            collaboration: true,
            resourceUsage: nil
        ))

        // 200 HTML on PUT-only session/_probe must be indeterminate (`nil`), never `true`.
        let spaSessionCaps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            if request.url?.path == "/api/collaboration/session/_probe" {
                return self.response(
                    for: request,
                    status: 200,
                    body: Data("<html>login</html>".utf8),
                    headers: ["Content-Type": "text/html"]
                )
            }
            return self.notFound(for: request)
        }
        XCTAssertEqual(spaSessionCaps, ServerCapabilities(
            serverKind: .unknown,
            roomsList: false,
            collaboration: nil,
            resourceUsage: false
        ))

        // 200 HTML on POST-only api/notebooks/run must be indeterminate (`nil`), never `true`.
        let spaRunCaps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            switch request.url?.path {
            case "/api/collaboration/session/_probe":
                return self.response(for: request, status: 405)
            case "/api/notebooks/run":
                return self.response(
                    for: request,
                    status: 200,
                    body: Data("<html>login</html>".utf8),
                    headers: ["Content-Type": "text/html"]
                )
            default:
                return self.notFound(for: request)
            }
        }
        XCTAssertEqual(spaRunCaps, ServerCapabilities(
            serverKind: .unknown,
            roomsList: false,
            collaboration: true,
            resourceUsage: false
        ))
    }

    func testRejectsNonHTTPSchemesWithoutSendingRequests() async {
        for raw in ["file:///etc/passwd", "ftp://example.com/", "ws://127.0.0.1:8888/"] {
            let endpoint = ServerEndpoint(base: URL(string: raw)!, token: "tok")
            let seen = RecordedRequests()
            let caps = await ServerCapabilities.probe(endpoint: endpoint) { request in
                seen.append(request)
                return self.notFound(for: request)
            }
            XCTAssertEqual(caps, .unknown)
            XCTAssertTrue(seen.all.isEmpty, "scheme \(raw) must not send any request")
        }
    }

    // MARK: - Redirect blocking & response size cap (real URLSession + URLProtocol)

    private final class MockProbeURLProtocol: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?
        static let lock = NSLock()
        nonisolated(unsafe) static var seenURLs: [URL] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            if let url = request.url {
                Self.lock.withLock { Self.seenURLs.append(url) }
            }
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.unknown))
                return
            }
            let (status, headers, body) = handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            if (300..<400).contains(status), let location = headers["Location"], let target = URL(string: location) {
                var redirected = URLRequest(url: target)
                redirected.httpMethod = "GET"
                client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    func testRealURLSessionBlocksRedirectsAndCapsResponseSize() async throws {
        let config = ServerCapabilities.makeSessionConfiguration()
        config.protocolClasses = [MockProbeURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            MockProbeURLProtocol.handler = nil
            MockProbeURLProtocol.lock.withLock { MockProbeURLProtocol.seenURLs = [] }
            session.invalidateAndCancel()
        }

        // 1. Redirect is never followed (no SSRF to redirected loopback/metadata host)
        //    and the raw 302 response is returned immediately without timing out.
        MockProbeURLProtocol.lock.withLock { MockProbeURLProtocol.seenURLs = [] }
        MockProbeURLProtocol.handler = { request in
            if request.url?.host == "169.254.169.254" {
                return (200, ["Content-Type": "application/json"], Data(#"{"rooms":[]}"#.utf8))
            }
            return (302, ["Location": "http://169.254.169.254/latest/meta-data/"], Data())
        }
        let endpoint = ServerEndpoint(base: URL(string: "https://remote.example/")!, token: "secret-tok")
        let redirectReq = ServerCapabilities.makeRequest(for: endpoint, path: "api/collaboration/rooms")
        let (redirectData, redirectResp) = try await ServerCapabilities.send(redirectReq, using: session, maxBytes: 1024)
        XCTAssertEqual((redirectResp as? HTTPURLResponse)?.statusCode, 302)
        XCTAssertTrue(redirectData.isEmpty)
        let redirectCaps = await ServerCapabilities.probe(endpoint: endpoint) { request in
            try await ServerCapabilities.send(request, using: session, maxBytes: 1024)
        }
        XCTAssertEqual(redirectCaps, .unknown)
        let seen = MockProbeURLProtocol.lock.withLock { MockProbeURLProtocol.seenURLs }
        XCTAssertFalse(seen.isEmpty)
        XCTAssertTrue(seen.allSatisfy { $0.host == "remote.example" }, "must never follow redirect to another host: \(seen)")

        // 2. Oversized response body exceeding `maxBytes` is rejected cleanly.
        MockProbeURLProtocol.handler = { _ in
            let huge = Data(repeating: 0x41, count: 4096)
            return (200, ["Content-Type": "application/json"], huge)
        }
        let req = ServerCapabilities.makeRequest(for: endpoint, path: "api/collaboration/rooms")
        do {
            _ = try await ServerCapabilities.send(req, using: session, maxBytes: 512)
            XCTFail("expected oversized response to throw")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .dataLengthExceedsMaximum)
        }
    }

    // MARK: - ATS fallback & task cancellation

    func testATSErrorFallsBackToMountedEndpointWhileOtherErrorsDoNot() async {
        let direct = ServerEndpoint(base: URL(string: "http://100.64.0.5:8888/")!, token: "tok")
        let mount = ServerEndpoint(base: URL(string: "http://127.0.0.1:8123/machines/m1/")!, token: "app-tok")

        // ATS block falls back through mount and detects stock Jupyter cleanly.
        let atsSeen = RecordedRequests()
        let atsCaps = await ServerCapabilities.probe(endpoint: direct, fallbackMounted: mount) { request in
            atsSeen.append(request)
            if request.url?.host == "100.64.0.5" {
                throw URLError(.appTransportSecurityRequiresSecureConnection)
            }
            return self.notFound(for: request)
        }
        XCTAssertEqual(atsCaps, ServerCapabilities(
            serverKind: .jupyter,
            roomsList: false,
            collaboration: false,
            resourceUsage: nil
        ))
        XCTAssertTrue(atsSeen.paths.contains("/machines/m1/api/collaboration/rooms"))
        XCTAssertFalse(atsSeen.paths.contains("/machines/m1/api/metrics/v1"))

        // Plain connection refused does NOT fall back.
        let offlineSeen = RecordedRequests()
        let offlineCaps = await ServerCapabilities.probe(endpoint: direct, fallbackMounted: mount) { request in
            offlineSeen.append(request)
            throw URLError(.cannotConnectToHost)
        }
        XCTAssertEqual(offlineCaps, .unknown)
        XCTAssertFalse(offlineSeen.paths.contains { $0.hasPrefix("/machines/") })
    }

    func testHonorsTaskCancellationBeforeAndDuringProbing() async {
        let endpoint = ServerEndpoint(base: URL(string: "http://127.0.0.1:8888/")!, token: "tok")

        // Pre-cancelled task issues zero requests.
        let preSeen = RecordedRequests()
        let preTask = Task<ServerCapabilities, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ServerCapabilities.probe(endpoint: endpoint) { request in
                preSeen.append(request)
                return self.notFound(for: request)
            }
        }
        let preResult = await preTask.value
        XCTAssertEqual(preResult, .unknown)
        XCTAssertTrue(preSeen.all.isEmpty)

        // Mid-probe cancellation after rooms 404 stops before probing session/_probe.
        let midSeen = RecordedRequests()
        var handle: Task<ServerCapabilities, Never>?
        let started = expectation(description: "rooms requested")
        handle = Task {
            await ServerCapabilities.probe(endpoint: endpoint) { request in
                midSeen.append(request)
                if request.url?.path == "/api/collaboration/rooms" {
                    started.fulfill()
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return self.notFound(for: request)
            }
        }
        await fulfillment(of: [started], timeout: 2)
        handle?.cancel()
        let midResult = await handle!.value
        XCTAssertEqual(midResult, .unknown)
        XCTAssertFalse(midSeen.paths.contains("/api/collaboration/session/_probe"))
    }

    // MARK: - Presentation formatting (RemotesView & RemoteEditor)

    func testPresentationFormattingForAllServerCombinations() {
        // 1. Current Ganymede: badge only, quiet row & editor note.
        let ganymede = ServerCapabilities(
            serverKind: .ganymede,
            roomsList: true,
            collaboration: true,
            resourceUsage: true
        )
        XCTAssertEqual(ganymede.kindBadge, "Ganymede")
        XCTAssertNil(ganymede.rowNote)
        XCTAssertNil(ganymede.detailNote)
        XCTAssertEqual(ganymede.detailRows.map(\.title), ["Live editing", "Journals", "Kernel usage"])
        XCTAssertEqual(ganymede.detailRows.map(\.value), ["Available", "Available", "Available"])

        // 2. Stock Jupyter without extensions.
        let stockJupyter = ServerCapabilities(
            serverKind: .jupyter,
            roomsList: false,
            collaboration: false,
            resourceUsage: false
        )
        XCTAssertEqual(stockJupyter.kindBadge, "Jupyter Server")
        XCTAssertEqual(
            stockJupyter.rowNote,
            "Live editing and journals aren’t available; notebooks save directly."
        )
        XCTAssertEqual(
            stockJupyter.detailNote,
            "Live editing needs jupyter-collaboration; notebooks open and save directly. "
                + "Journals aren’t available on this server."
        )
        XCTAssertEqual(stockJupyter.detailRows.map(\.value), ["Not available", "Not available", "Not available"])

        // 3. Stock Jupyter with jupyter-collaboration only (no resource usage).
        let jupyterCollab = ServerCapabilities(
            serverKind: .jupyter,
            roomsList: false,
            collaboration: true,
            resourceUsage: false
        )
        XCTAssertEqual(jupyterCollab.kindBadge, "Jupyter Server")
        XCTAssertEqual(jupyterCollab.rowNote, "Journals aren’t available on this server.")
        XCTAssertEqual(jupyterCollab.detailNote, "Journals aren’t available on this server.")
        XCTAssertEqual(jupyterCollab.detailRows.map(\.value), ["Available", "Not available", "Not available"])

        // 4. Mounted stock Jupyter (resourceUsage == nil omitted from detailRows).
        let mountedJupyter = ServerCapabilities(
            serverKind: .jupyter,
            roomsList: false,
            collaboration: false,
            resourceUsage: nil
        )
        XCTAssertEqual(mountedJupyter.detailRows.map(\.title), ["Live editing", "Journals"])
        XCTAssertEqual(mountedJupyter.rowNote, "Live editing and journals aren’t available; notebooks save directly.")

        // 5. Older Ganymede lacking rooms list.
        let oldGanymede = ServerCapabilities(
            serverKind: .ganymede,
            roomsList: false,
            collaboration: true,
            resourceUsage: true
        )
        XCTAssertEqual(oldGanymede.kindBadge, "Ganymede")
        XCTAssertEqual(oldGanymede.rowNote, "Journals aren’t available on this server.")
        XCTAssertEqual(oldGanymede.detailNote, "Journals aren’t available on this server.")

        // 6. Unknown / unreachable server stays quiet in list.
        XCTAssertNil(ServerCapabilities.unknown.kindBadge)
        XCTAssertNil(ServerCapabilities.unknown.rowNote)
        XCTAssertNil(ServerCapabilities.unknown.detailNote)
        XCTAssertTrue(ServerCapabilities.unknown.detailRows.isEmpty)
    }

    // MARK: - RemoteCapabilitiesStore lifecycle

    @MainActor
    func testRemoteCapabilitiesStoreCachesInvalidatesOnEndpointChangeAndBlocksStaleOverwrite() async {
        let id = UUID()
        let ep1 = ServerEndpoint(base: URL(string: "http://host1:8888/")!, token: "t1")
        let ep2 = ServerEndpoint(base: URL(string: "http://host2:8888/")!, token: "t2")
        let ep2NewToken = ServerEndpoint(base: URL(string: "http://host2:8888/")!, token: "t3")

        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var continuations: [URL: CheckedContinuation<ServerCapabilities, Never>] = [:]
            var probeCount = 0

            func wait(for target: RemoteProbeTarget) async -> ServerCapabilities {
                await withCheckedContinuation { cont in
                    lock.withLock {
                        probeCount += 1
                        continuations[target.endpoint.base] = cont
                    }
                }
            }

            func resolve(_ base: URL, with caps: ServerCapabilities) {
                let cont = lock.withLock { continuations.removeValue(forKey: base) }
                cont?.resume(returning: caps)
            }
        }

        let gate = Gate()
        let store = RemoteCapabilitiesStore { target in
            await gate.wait(for: target)
        }

        // Start probe for ep1.
        let t1 = RemoteProbeTarget(endpoint: ep1, fallbackMounted: nil)
        store.sync(targets: [id: t1], startProbing: true)
        XCTAssertEqual(store.state(for: id, matching: ep1), .probing)
        await Task.yield()

        // Switch to ep2 while ep1 probe is still in flight: stale entry clears immediately.
        let t2 = RemoteProbeTarget(endpoint: ep2, fallbackMounted: nil)
        store.sync(targets: [id: t2], startProbing: true)
        XCTAssertNil(store.state(for: id, matching: ep1))
        XCTAssertEqual(store.state(for: id, matching: ep2), .probing)
        await Task.yield()

        // Late resolution for ep1 must NOT overwrite ep2's probing state.
        let ganymede = ServerCapabilities(serverKind: .ganymede, roomsList: true, collaboration: true, resourceUsage: true)
        gate.resolve(ep1.base, with: ganymede)
        await Task.yield()
        XCTAssertEqual(store.state(for: id, matching: ep2), .probing)

        // Resolve ep2 as stock Jupyter.
        let jupyter = ServerCapabilities(serverKind: .jupyter, roomsList: false, collaboration: false, resourceUsage: false)
        gate.resolve(ep2.base, with: jupyter)
        for _ in 0..<10 where store.capabilities(for: id, matching: ep2) == nil {
            await Task.yield()
        }
        XCTAssertEqual(store.capabilities(for: id, matching: ep2), jupyter)

        // Syncing again with the same endpoint reuses the cached result (no new probe).
        let countBefore = gate.probeCount
        store.sync(targets: [id: t2], startProbing: true)
        XCTAssertEqual(gate.probeCount, countBefore)
        XCTAssertEqual(store.capabilities(for: id, matching: ep2), jupyter)

        // Changing ONLY the token invalidates cached capabilities immediately.
        let t2NewToken = RemoteProbeTarget(endpoint: ep2NewToken, fallbackMounted: nil)
        store.sync(targets: [id: t2NewToken], startProbing: false)
        XCTAssertNil(store.state(for: id, matching: ep2NewToken))
        XCTAssertNil(store.state(for: id))

        // Recording a known result works directly and removing the remote clears it.
        store.record(ganymede, for: id, target: t2NewToken)
        XCTAssertEqual(store.capabilities(for: id, matching: ep2NewToken), ganymede)
        store.sync(targets: [:], startProbing: false)
        XCTAssertNil(store.state(for: id))
    }

    @MainActor
    func testRemoteCapabilitiesStoreRetriesUnknownResultWhenSettingsReopens() async {
        let id = UUID()
        let ep = ServerEndpoint(base: URL(string: "http://host1:8888/")!, token: "t1")
        let target = RemoteProbeTarget(endpoint: ep, fallbackMounted: nil)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var calls = 0
            func next() -> Int {
                lock.withLock {
                    calls += 1
                    return calls
                }
            }
        }

        let counter = Counter()
        let store = RemoteCapabilitiesStore { _ in
            let attempt = counter.next()
            if attempt == 1 { return .unknown }
            return ServerCapabilities(serverKind: .jupyter, roomsList: false, collaboration: false, resourceUsage: false)
        }

        store.sync(targets: [id: target], startProbing: true)
        for _ in 0..<20 where store.capabilities(for: id) == nil {
            await Task.yield()
        }
        XCTAssertEqual(store.capabilities(for: id), .unknown)

        // Reopening Settings (`sync(startProbing: true)`) retries the previously `.unknown` server.
        store.sync(targets: [id: target], startProbing: true)
        for _ in 0..<20 where store.capabilities(for: id)?.serverKind != .jupyter {
            await Task.yield()
        }
        XCTAssertEqual(store.capabilities(for: id)?.serverKind, .jupyter)
        XCTAssertEqual(counter.calls, 2)
    }

    func testStockJupyterSessionWithoutMetricsHidesMemoryCleanly() {
        let session = PageState.Session(
            id: "s1",
            path: "nb.ipynb",
            kernel: "Python 3",
            state: "idle",
            memory: nil
        )
        XCTAssertNil(session.memoryLabel)
        var pageState = PageState()
        pageState.path = "nb.ipynb"
        pageState.running = [session]
        let bar = StatusBarContent.make(header: nil, state: pageState)
        XCTAssertNil(bar.memory)
    }
}
