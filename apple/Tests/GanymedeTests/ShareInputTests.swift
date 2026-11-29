import DeviceBridge
import UniformTypeIdentifiers
import XCTest
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Share extension memory guard and input loading tests (#476).
final class ShareInputTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-input-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: ShareMemoryGuard

    @MainActor
    func testMemoryGuardTriggersImmediatelyWhenAlreadyBelowFloor() async {
        var ran = false
        let guardWatcher = ShareMemoryGuard(
            minimumBytes: 16 * 1024 * 1024,
            pollInterval: 0.01,
            availableMemory: { 8 * 1024 * 1024 }
        )
        let result = await guardWatcher.run {
            ran = true
            return ScriptResult(value: "ok")
        }
        XCTAssertFalse(ran, "should stop before starting the run when memory is already below floor")
        XCTAssertEqual(result.error, ShareMemoryGuard.lowMemoryError)
    }

    @MainActor
    func testMemoryGuardStopsAwaitingWhenMemoryDropsMidRun() async {
        let readings = MemorySequence([64 * 1024 * 1024, 32 * 1024 * 1024, 8 * 1024 * 1024])
        let guardWatcher = ShareMemoryGuard(
            minimumBytes: 16 * 1024 * 1024,
            pollInterval: 0.01,
            availableMemory: { readings.next() }
        )
        let started = Date()
        var pending: CheckedContinuation<ScriptResult, Never>?
        defer { pending?.resume(returning: ScriptResult(value: "late")) }
        // Operation that ignores cancellation (as ScriptRunner's continuation does).
        let result = await guardWatcher.run {
            await withCheckedContinuation { (continuation: CheckedContinuation<ScriptResult, Never>) in
                pending = continuation
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(result.error, ShareMemoryGuard.lowMemoryError)
        XCTAssertLessThan(elapsed, 2.0, "must stop awaiting immediately rather than hanging")
    }

    @MainActor
    func testMemoryGuardTriggersWhenPositiveMemoryCollapsesToZero() async {
        let readings = MemorySequence([64 * 1024 * 1024, 0])
        let guardWatcher = ShareMemoryGuard(
            minimumBytes: 16 * 1024 * 1024,
            pollInterval: 0.01,
            availableMemory: { readings.next() }
        )
        let result = await guardWatcher.run {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return ScriptResult(value: "late")
        }
        XCTAssertEqual(result.error, ShareMemoryGuard.lowMemoryError)
    }

    @MainActor
    func testMemoryGuardIgnoresZeroWhenOSReportsUnavailable() async {
        let guardWatcher = ShareMemoryGuard(
            minimumBytes: 16 * 1024 * 1024,
            pollInterval: 0.01,
            availableMemory: { 0 }
        )
        let result = await guardWatcher.run {
            try? await Task.sleep(nanoseconds: 60_000_000)
            return ScriptResult(value: "done")
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.value, "done")
    }

    @MainActor
    func testMemoryGuardStaysQuietAboveThreshold() async {
        let guardWatcher = ShareMemoryGuard(
            minimumBytes: 16 * 1024 * 1024,
            pollInterval: 0.01,
            availableMemory: { 32 * 1024 * 1024 }
        )
        let result = await guardWatcher.run {
            try? await Task.sleep(nanoseconds: 60_000_000)
            return ScriptResult(value: "healthy")
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.value, "healthy")
    }

    @MainActor
    func testMemoryGuardCutsOffRealScriptRunnerRun() async throws {
        let engine = try XCTUnwrap(
            ScriptRunner.bundledEngine(in: Bundle(for: Self.self)),
            "build/runner/engine.js is missing: run apple/scripts/bootstrap.sh"
        )
        let readings = MemorySequence([64 * 1024 * 1024, 64 * 1024 * 1024, 4 * 1024 * 1024])
        let guardWatcher = ShareMemoryGuard(
            minimumBytes: 16 * 1024 * 1024,
            pollInterval: 0.01,
            availableMemory: { readings.next() }
        )
        let runner = ScriptRunner(
            bridge: DeviceBridge(),
            notebook: "/tmp/share-mem-test.ipynb",
            timeLimit: 10,
            engine: engine
        )
        let started = Date()
        let result = await guardWatcher.run {
            await runner.run(.script("await new Promise(() => {})"))
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(result.error, ShareMemoryGuard.lowMemoryError)
        XCTAssertLessThan(elapsed, 2.0, "memory guard must cut off before the 10-second time limit")
    }

    // MARK: ShareInput loadFileRepresentation

    func testLoadsFileRepresentationWithinBudgetBeforeTempFileIsRemoved() async throws {
        let payload = Data("%PDF-1.4\nhello\n".utf8)
        let provider = NSItemProvider()
        provider.suggestedName = "report"
        let tempDir = folder!
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.pdf.identifier,
            fileOptions: [],
            visibility: .all
        ) { completion in
            let temp = tempDir.appendingPathComponent("ephemeral-\(UUID().uuidString).pdf")
            try? payload.write(to: temp)
            completion(temp, false, nil)
            // Real NSItemProvider deletes the temporary file immediately after the callback returns.
            try? FileManager.default.removeItem(at: temp)
            return nil
        }

        let items = await ShareInput.load([provider], budget: 1024)
        XCTAssertEqual(items, [.file(name: "report.pdf", type: "application/pdf", data: payload)])
    }

    func testRejectsOverBudgetFileRepresentationWithoutFallingBackToInMemoryLoad() async throws {
        // 100 MiB sparse file takes negligible disk/time on APFS and proves the
        // size check runs before reading bytes into RAM.
        let hugeFile = folder.appendingPathComponent("huge.pdf")
        FileManager.default.createFile(atPath: hugeFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: hugeFile)
        try handle.truncate(atOffset: 100 * 1024 * 1024)
        try handle.close()

        let provider = NSItemProvider()
        let fallbackCalled = LockedFlag()
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.pdf.identifier,
            fileOptions: [],
            visibility: .all
        ) { completion in
            completion(hugeFile, false, nil)
            return nil
        }
        // A secondary loadItem handler that must NEVER be invoked once
        // loadFileRepresentation already saw an over-budget file.
        provider.registerItem(forTypeIdentifier: UTType.image.identifier) { completion, _, _ in
            fallbackCalled.set()
            completion?(Data(count: 10) as NSData, nil)
        }

        let items = await ShareInput.load([provider], budget: 1024)
        XCTAssertTrue(items.isEmpty, "file exceeding budget must be rejected cleanly")
        XCTAssertFalse(fallbackCalled.value, "must not fall back to loadItem after over-budget file representation")
    }

    func testFileRepresentationsEnforceCumulativeBudgetAcrossProviders() async throws {
        let first = folder.appendingPathComponent("one.pdf")
        let second = folder.appendingPathComponent("two.pdf")
        try Data(repeating: 1, count: 60).write(to: first)
        try Data(repeating: 2, count: 60).write(to: second)

        func makeProvider(_ url: URL, name: String) -> NSItemProvider {
            let provider = NSItemProvider()
            provider.suggestedName = name
            provider.registerFileRepresentation(
                forTypeIdentifier: UTType.pdf.identifier,
                fileOptions: [],
                visibility: .all
            ) { completion in
                completion(url, false, nil)
                return nil
            }
            return provider
        }

        let items = await ShareInput.load(
            [makeProvider(first, name: "one.pdf"), makeProvider(second, name: "two.pdf")],
            budget: 100
        )
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first, .file(name: "one.pdf", type: "application/pdf", data: Data(repeating: 1, count: 60)))
    }

    // MARK: ShareInput PlatformImage (NSImage / UIImage)

    func testLoadsImageProviderYieldingPlatformImageAsPNG() async throws {
        let img = try makeTestImage(width: 24, height: 24, noisy: false)
        let provider = NSItemProvider(item: img, typeIdentifier: UTType.image.identifier)
        provider.suggestedName = "snapshot.tiff"

        let items = await ShareInput.load([provider], budget: 1024 * 1024)
        XCTAssertEqual(items.count, 1)
        guard case let .file(name, type, data) = items.first else {
            return XCTFail("expected encoded image file item, got \(items)")
        }
        XCTAssertEqual(name, "snapshot.png")
        XCTAssertEqual(type, "image/png")
        XCTAssertTrue(data.starts(with: [0x89, 0x50, 0x4E, 0x47]), "PNG header")
    }

    func testLoadsLoadItemOnlyImageProviderYieldingPlatformImageAsPNG() async throws {
        let img = try makeTestImage(width: 24, height: 24, noisy: false)
        let provider = NSItemProvider()
        provider.suggestedName = "direct"
        provider.registerItem(forTypeIdentifier: UTType.image.identifier) { completion, expectedClass, _ in
            // Refuse URL/file coercion so loadFileRepresentation fails and ShareInput
            // exercises the loadItem -> PlatformImage fallback path.
            if expectedClass == NSURL.self {
                completion?(nil, CocoaError(.fileNoSuchFile))
            } else {
                completion?(img, nil)
            }
        }

        let items = await ShareInput.load([provider], budget: 1024 * 1024)
        XCTAssertEqual(items.count, 1)
        guard case let .file(name, type, data) = items.first else {
            return XCTFail("expected encoded image file item, got \(items)")
        }
        XCTAssertEqual(name, "direct.png")
        XCTAssertEqual(type, "image/png")
        XCTAssertTrue(data.starts(with: [0x89, 0x50, 0x4E, 0x47]), "PNG header")
    }

    func testImageFallsBackToJPEGWhenPNGExceedsBudgetAndRejectsWhenBothExceed() throws {
        let noisy = try makeTestImage(width: 256, height: 256, noisy: true)
        let full = try XCTUnwrap(ShareInput.image(noisy, suggestedName: "photo", budget: 10 * 1024 * 1024))
        guard case let .file(pngName, pngType, pngData) = full else {
            return XCTFail("expected PNG file")
        }
        XCTAssertEqual(pngName, "photo.png")
        XCTAssertEqual(pngType, "image/png")

        // Budget smaller than PNG forces JPEG fallback (noisy RGB compresses much smaller in JPEG).
        let jpegItem = try XCTUnwrap(ShareInput.image(noisy, suggestedName: "photo.heic", budget: pngData.count - 1))
        guard case let .file(jpegName, jpegType, jpegData) = jpegItem else {
            return XCTFail("expected JPEG file")
        }
        XCTAssertEqual(jpegName, "photo.jpg")
        XCTAssertEqual(jpegType, "image/jpeg")
        XCTAssertTrue(jpegData.starts(with: [0xFF, 0xD8, 0xFF]), "JPEG header")
        XCTAssertLessThan(jpegData.count, pngData.count)

        // Default name when nil.
        let unnamed = try XCTUnwrap(ShareInput.image(noisy, suggestedName: nil, budget: pngData.count - 1))
        guard case let .file(defaultName, _, _) = unnamed else {
            return XCTFail("expected file")
        }
        XCTAssertEqual(defaultName, "shared.jpg")

        // Smaller than both PNG and JPEG: rejected cleanly.
        XCTAssertNil(ShareInput.image(noisy, suggestedName: "photo", budget: jpegData.count - 1))
        XCTAssertNil(ShareInput.image(noisy, suggestedName: "photo", budget: 0))
    }

    func testLoadsNSItemProviderCreatedWithObjectImage() async throws {
        let img = try makeTestImage(width: 16, height: 16, noisy: false)
        let provider = NSItemProvider(object: img)
        let items = await ShareInput.load([provider], budget: 1024 * 1024)
        XCTAssertEqual(items.count, 1)
        if case let .file(_, type, data) = items.first {
            XCTAssertFalse(data.isEmpty)
            XCTAssertTrue(type.hasPrefix("image/"), "expected image MIME type, got \(type)")
        } else {
            XCTFail("expected image file item")
        }
    }

    // MARK: Helpers

    private func makeTestImage(width: Int, height: Int, noisy: Bool) throws -> ShareInput.PlatformImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in stride(from: 0, to: bytes.count, by: 4) {
            if noisy {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                bytes[i] = UInt8((state >> 24) & 0xFF)
                bytes[i + 1] = UInt8((state >> 32) & 0xFF)
                bytes[i + 2] = UInt8((state >> 40) & 0xFF)
                bytes[i + 3] = 255
            } else {
                bytes[i] = 40
                bytes[i + 1] = 120
                bytes[i + 2] = 220
                bytes[i + 3] = 255
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let context = try XCTUnwrap(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            )
        )
        let cgImage = try XCTUnwrap(context.makeImage())
        #if os(macOS)
        return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
        #else
        return UIImage(cgImage: cgImage)
        #endif
    }
}

private final class MemorySequence: @unchecked Sendable {
    private let lock = NSLock()
    private let values: [Int]
    private var index = 0

    init(_ values: [Int]) {
        self.values = values
    }

    func next() -> Int {
        lock.withLock {
            let value = values[min(index, values.count - 1)]
            if index + 1 < values.count { index += 1 }
            return value
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}
