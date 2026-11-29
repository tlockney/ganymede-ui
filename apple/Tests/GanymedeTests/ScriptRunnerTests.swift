import DeviceBridge
import XCTest

// The headless script runner (#69, #446, a spike): the engine bundle from
// `npm run build:runner` in a JavaScriptCore context, with no web view.
@MainActor
final class ScriptRunnerTests: XCTestCase {
    private func engine() throws -> String {
        try XCTUnwrap(ScriptRunner.bundledEngine(in: Bundle(for: Self.self)), "build/runner/engine.js is missing: run apple/scripts/bootstrap.sh")
    }

    private func run(_ source: ScriptSource, input: RunInput = RunInput(), timeLimit: TimeInterval = 10) async throws -> ScriptResult {
        let runner = try ScriptRunner(bridge: DeviceBridge(), notebook: "/tmp/run.ipynb", input: input, timeLimit: timeLimit, engine: engine())
        return await runner.run(source)
    }

    func testReturnsTheValueOfTypeScript() async throws {
        let result = try await run(.script("const n: number = 20\nreturn n + 22"))
        XCTAssertNil(result.error)
        XCTAssertEqual(result.value, "42")
    }

    func testRunsNotebookCellsInOrderWithAwait() async throws {
        let notebook = """
        {"cells": [
          {"cell_type": "code", "source": ["let total = 1\\n", "await new Promise((r) => setTimeout(r, 10))"]},
          {"cell_type": "markdown", "source": "not code"},
          {"cell_type": "code", "source": "total += 1\\nconsole.log('total', total)\\nreturn {total}"}
        ], "metadata": {"language_info": {"name": "typescript"}}, "nbformat": 4, "nbformat_minor": 5}
        """
        let source = try ScriptSource.notebook(Data(notebook.utf8))
        XCTAssertEqual(source.sources.count, 2)
        let result = try await run(source)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.value, #"{"total":2}"#)
        XCTAssertEqual(result.log, ["log: total 2"])
    }

    func testReadsInputAndHandsBackOutput() async throws {
        let result = try await run(
            .script("const text = device.input?.text ?? ''\nawait device.output({ text: text.toUpperCase() })"),
            input: RunInput(text: "shared text")
        )
        XCTAssertNil(result.error)
        XCTAssertEqual(result.output?.text, "SHARED TEXT")
    }

    func testReadsInputAndHandsBackURLAndFiles() async throws {
        let script = """
        const bytes = new Uint8Array([1, 2, 3, 4])
        await device.output({
          text: 'done',
          url: 'https://example.com/report',
          files: [{ name: 'out.bin', data: bytes }],
        })
        """
        let result = try await run(.script(script))
        XCTAssertNil(result.error)
        XCTAssertEqual(result.output?.text, "done")
        XCTAssertEqual(result.output?.url, URL(string: "https://example.com/report"))
        XCTAssertEqual(result.output?.files, [RunFile(name: "out.bin", data: Data([1, 2, 3, 4]))])
    }

    func testReportsAnError() async throws {
        let result = try await run(.script("throw new TypeError('nope')"))
        XCTAssertEqual(result.error, "TypeError: nope")
    }

    func testRejectsImports() async throws {
        let result = try await run(.script("import x from 'y'\nreturn x"))
        XCTAssertEqual(result.error?.hasPrefix("SyntaxError"), true)
    }

    func testRunsRepeatingIntervalAndClearsCleanly() async throws {
        let script = """
        let count = 0
        await new Promise<void>((resolve) => {
          const id = setInterval(() => {
            count += 1
            if (count === 3) {
              clearInterval(id)
              resolve()
            }
          }, 5)
        })
        return count
        """
        let result = try await run(.script(script), timeLimit: 5)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.value, "3")
    }

    func testStopsWaitingAfterTheTimeLimit() async throws {
        let result = try await run(.script("await new Promise(() => {})"), timeLimit: 0.2)
        XCTAssertEqual(result.error, "the run took longer than 0.2 seconds and was stopped")
    }

    func testNonYieldingLoopTimesOutWithoutBlockingMainThread() async throws {
        // A synchronous loop that never yields for 1.5s, with a 0.15s time limit.
        // If JSC ran on @MainActor, the main actor would freeze for >=1.5s and
        // the ticker below would record zero ticks before the loop ended.
        let loopScript = "const end = Date.now() + 1500; while (Date.now() < end) {}"
        let runner = try ScriptRunner(bridge: DeviceBridge(), notebook: "/tmp/loop.ipynb", timeLimit: 0.15, engine: engine())

        var mainActorTicks = 0
        var maxTickGap: Duration = .zero
        let ticker = Task { @MainActor in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(20))
                if Task.isCancelled { break }
                let now = ContinuousClock.now
                let gap = now - last
                if gap > maxTickGap { maxTickGap = gap }
                last = now
                mainActorTicks += 1
            }
        }

        let started = ContinuousClock.now
        let result = await runner.run(.script(loopScript))
        let elapsed = ContinuousClock.now - started
        ticker.cancel()
        _ = await ticker.result

        XCTAssertEqual(result.error, "the run took longer than 0.15 seconds and was stopped")
        XCTAssertLessThan(elapsed, .milliseconds(900), "run() should time out promptly instead of waiting for the 1.5s tight loop")
        XCTAssertGreaterThanOrEqual(mainActorTicks, 3, "main actor must remain responsive during a non-yielding JS loop")
        XCTAssertLessThan(maxTickGap, .milliseconds(400), "main actor should not stall while JS spins off-thread")
    }

    func testFetchTakesOnlyHTTP() async {
        let reply = await ScriptRunner.fetch(#"{"url": "file:///etc/hosts"}"#, session: URLSession(configuration: .ephemeral))
        XCTAssertTrue(reply.contains("http or https"))
    }

    func testFetchFastFailsOnOversizedContentLengthWithoutDownloadingBody() async throws {
        let id = UUID().uuidString
        let tracker = CountingStreamTracker()
        CountingStreamURLProtocol.register(
            id: id,
            config: .init(
                contentLength: DeviceBridge.maxBinaryBytes + 1,
                chunkSize: 64 * 1024,
                totalChunks: 4,
                chunkDelayMs: 10,
                tracker: tracker
            )
        )
        defer { CountingStreamURLProtocol.unregister(id: id) }

        let session = makeCountingSession()
        defer { session.invalidateAndCancel() }

        let reply = await ScriptRunner.fetch(#"{"url": "https://stream.test/\#(id)"}"#, session: session)
        let json = try parseReply(reply)
        XCTAssertEqual(json["error"] as? String, "the response is over 16 MiB")
        XCTAssertEqual(tracker.bytesProduced, 0, "Oversized Content-Length must abort before reading any body bytes")
    }

    func testFetchStreamsChunkedResponseAndCancelsAt16MiBCap() async throws {
        let id = UUID().uuidString
        let tracker = CountingStreamTracker()
        // Unknown Content-Length (chunked stream): 32 chunks of 1 MiB (32 MiB total).
        // Streamed fetch must cancel right after exceeding 16 MiB instead of downloading all 32 MiB.
        let oneMiB = 1024 * 1024
        CountingStreamURLProtocol.register(
            id: id,
            config: .init(
                contentLength: nil,
                chunkSize: oneMiB,
                totalChunks: 32,
                chunkDelayMs: 5,
                tracker: tracker
            )
        )
        defer { CountingStreamURLProtocol.unregister(id: id) }

        let session = makeCountingSession()
        defer { session.invalidateAndCancel() }

        let reply = await ScriptRunner.fetch(#"{"url": "https://stream.test/\#(id)"}"#, session: session)
        let json = try parseReply(reply)
        XCTAssertEqual(json["error"] as? String, "the response is over 16 MiB")
        XCTAssertTrue(tracker.stopLoadingCalled, "Exceeding 16 MiB must cancel the in-flight stream")
        XCTAssertGreaterThan(tracker.bytesProduced, DeviceBridge.maxBinaryBytes)
        XCTAssertLessThanOrEqual(
            tracker.bytesProduced,
            DeviceBridge.maxBinaryBytes + 2 * oneMiB,
            "Streamed fetch must stop right after exceeding 16 MiB instead of downloading the remaining chunks"
        )
    }

    func testFetchAllowsExactCapAndRejectsOneByteOver() async throws {
        let okID = UUID().uuidString
        let okTracker = CountingStreamTracker()
        CountingStreamURLProtocol.register(
            id: okID,
            config: .init(contentLength: nil, chunkSize: 256, totalChunks: 4, chunkDelayMs: 0, tracker: okTracker)
        )
        defer { CountingStreamURLProtocol.unregister(id: okID) }

        let overID = UUID().uuidString
        let overTracker = CountingStreamTracker()
        CountingStreamURLProtocol.register(
            id: overID,
            config: .init(contentLength: nil, chunkSize: 257, totalChunks: 4, chunkDelayMs: 2, tracker: overTracker)
        )
        defer { CountingStreamURLProtocol.unregister(id: overID) }

        let session = makeCountingSession()
        defer { session.invalidateAndCancel() }

        let okReply = await ScriptRunner.fetch(#"{"url": "https://stream.test/\#(okID)"}"#, session: session, maxBytes: 1024)
        let okJSON = try parseReply(okReply)
        XCTAssertNil(okJSON["error"])
        XCTAssertEqual(okJSON["status"] as? Int, 200)
        let decoded = Data(base64Encoded: try XCTUnwrap(okJSON["body"] as? String))
        XCTAssertEqual(decoded?.count, 1024)

        let overReply = await ScriptRunner.fetch(#"{"url": "https://stream.test/\#(overID)"}"#, session: session, maxBytes: 1024)
        let overJSON = try parseReply(overReply)
        XCTAssertEqual(overJSON["error"] as? String, "the response is over 1024 bytes")
        XCTAssertTrue(overTracker.stopLoadingCalled)
    }

    func testFetchRejectsRedirectToNonHTTP() async throws {
        let id = UUID().uuidString
        let tracker = CountingStreamTracker()
        CountingStreamURLProtocol.register(
            id: id,
            config: .init(
                contentLength: 0,
                chunkSize: 0,
                totalChunks: 0,
                chunkDelayMs: 0,
                redirectLocation: "file:///etc/hosts",
                tracker: tracker
            )
        )
        defer { CountingStreamURLProtocol.unregister(id: id) }

        let session = makeCountingSession()
        defer { session.invalidateAndCancel() }

        let reply = await ScriptRunner.fetch(#"{"url": "https://stream.test/\#(id)"}"#, session: session)
        let json = try parseReply(reply)
        let error = try XCTUnwrap(json["error"] as? String)
        XCTAssertTrue(error.contains("http or https"), "Expected http/https error, got: \(error)")
    }

    func testNotebookLanguagePicksJavaScript() throws {
        let notebook = #"{"cells": [], "metadata": {"language_info": {"name": "JavaScript"}}}"#
        XCTAssertEqual(try ScriptSource.notebook(Data(notebook.utf8)).language, "javascript")
        XCTAssertThrowsError(try ScriptSource.notebook(Data("[]".utf8)))
    }

    // MARK: Helpers

    private func makeCountingSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CountingStreamURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func parseReply(_ reply: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }
}

private final class CountingStreamTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var _bytesProduced = 0
    private var _chunksProduced = 0
    private var _stopLoadingCalled = false

    var bytesProduced: Int {
        lock.lock()
        defer { lock.unlock() }
        return _bytesProduced
    }

    var chunksProduced: Int {
        lock.lock()
        defer { lock.unlock() }
        return _chunksProduced
    }

    var stopLoadingCalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _stopLoadingCalled
    }

    func recordChunk(size: Int) {
        lock.lock()
        _chunksProduced += 1
        _bytesProduced += size
        lock.unlock()
    }

    func markStopped() {
        lock.lock()
        _stopLoadingCalled = true
        lock.unlock()
    }
}

private final class CountingStreamURLProtocol: URLProtocol {
    struct Config: Sendable {
        var contentLength: Int?
        var chunkSize: Int
        var totalChunks: Int
        var chunkDelayMs: Int
        var redirectLocation: String?
        var tracker: CountingStreamTracker
    }

    private static let registryLock = NSLock()
    private static var configs: [String: Config] = [:]

    static func register(id: String, config: Config) {
        registryLock.lock()
        configs[id] = config
        registryLock.unlock()
    }

    static func unregister(id: String) {
        registryLock.lock()
        configs.removeValue(forKey: id)
        registryLock.unlock()
    }

    private static func config(for url: URL?) -> Config? {
        guard let url else { return nil }
        let id = url.lastPathComponent
        registryLock.lock()
        defer { registryLock.unlock() }
        return configs[id]
    }

    private let stopLock = NSLock()
    private var stopped = false
    private let streamQueue = DispatchQueue(label: "CountingStreamURLProtocol.stream")
    private var activeTracker: CountingStreamTracker?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "stream.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    private var isStopped: Bool {
        stopLock.lock()
        defer { stopLock.unlock() }
        return stopped
    }

    override func startLoading() {
        guard let url = request.url, let config = Self.config(for: url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        activeTracker = config.tracker

        if let location = config.redirectLocation, let target = URL(string: location) {
            let redirect = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
            return
        }

        var headers: [String: String] = ["Content-Type": "application/octet-stream"]
        if let contentLength = config.contentLength {
            headers["Content-Length"] = "\(contentLength)"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        let chunk = Data(repeating: 0x41, count: config.chunkSize)
        func emit(_ index: Int) {
            guard !isStopped else { return }
            guard index < config.totalChunks else {
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            config.tracker.recordChunk(size: chunk.count)
            client?.urlProtocol(self, didLoad: chunk)
            if config.chunkDelayMs > 0 {
                streamQueue.asyncAfter(deadline: .now() + .milliseconds(config.chunkDelayMs)) {
                    emit(index + 1)
                }
            } else {
                streamQueue.async {
                    emit(index + 1)
                }
            }
        }

        if config.chunkDelayMs > 0 {
            streamQueue.asyncAfter(deadline: .now() + .milliseconds(config.chunkDelayMs)) {
                emit(0)
            }
        } else {
            streamQueue.async {
                emit(0)
            }
        }
    }

    override func stopLoading() {
        stopLock.lock()
        stopped = true
        stopLock.unlock()
        activeTracker?.markStopped()
    }
}
