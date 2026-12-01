#if os(macOS)
import Darwin
import Foundation
import XCTest

/// Unit tests for multi-server Ganymede discovery, file-hygiene checks,
/// loopback socket verification, and LaunchAgent vs Other Servers
/// disambiguation (#1091).
final class MenuBarDiscoveryTests: XCTestCase {
    private let team = "ABCDE12345"
    private let helper = BackgroundServer.helperIdentifier
    private let helperPath = "/Applications/Ganymede.app/Contents/Helpers/ganymede"
    private let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("menubar-discovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private struct FakeProbe: ThisMacProbe {
        var teamIdentifier: String? = "ABCDE12345"
        var helperIdentifier: String? = BackgroundServer.helperIdentifier
        var helperPath: String? = "/Applications/Ganymede.app/Contents/Helpers/ganymede"
        var bundledVersion: String? = "0.18.0"
        var running: Set<Int32> = []
        var paths: [Int32: String] = [:]
        var signatures: [Int32: (team: String, identifier: String)] = [:]
        var listeners: [Int32: [(host: String, port: Int)]] = [:]
        var parentPIDs: [Int32: Int32] = [:]

        func infoFiles(in directory: URL) -> [URL] { AppMCP.serverInfoFiles(in: directory) }
        func isRunning(_ pid: Int32) -> Bool { running.contains(pid) }
        func executablePath(of pid: Int32) -> String? { paths[pid] }

        func hasSignature(pid: Int32, team: String, identifier: String) -> Bool {
            guard let sig = signatures[pid] else { return false }
            return sig.team == team && sig.identifier == identifier
        }

        func isListening(pid: Int32, port: Int, host: String) -> Bool {
            (listeners[pid] ?? []).contains { $0.port == port && $0.host == host }
        }

        func isListeningOnWildcard(pid: Int32, port: Int) -> Bool {
            (listeners[pid] ?? []).contains {
                $0.port == port && ThisMacServer.isWildcardAddress($0.host)
            }
        }

        func parentPID(of pid: Int32) -> Int32? { parentPIDs[pid] }
    }

    @discardableResult
    private func writeInfo(
        pid: Int32,
        port: Int = 8888,
        url: String? = nil,
        hostname: String = "127.0.0.1",
        rootDir: String = "/Users/me",
        token: String = "tok",
        version: String? = "0.18.0",
        role: String? = nil,
        extra: [String: Any] = [:],
        permissions: Int = 0o600,
        name: String? = nil
    ) throws -> URL {
        var fields: [String: Any] = [
            "url": url ?? "http://127.0.0.1:\(port)/",
            "hostname": hostname,
            "port": port,
            "sock": "",
            "secure": false,
            "base_url": "/",
            "token": token,
            "root_dir": rootDir,
            "password": false,
            "pid": Int(pid),
            "version": "2.21.1",
        ]
        if let version { fields["ganymede_version"] = version }
        if let role { fields["role"] = role }
        for (key, value) in extra { fields[key] = value }

        let file = directory.appendingPathComponent(name ?? "jpserver-\(pid).json")
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        try data.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        return file
    }

    // MARK: File hygiene rejections

    func testFileHygieneRejectsSymlinksBadPermissionsOversizeAndWrongOwner() throws {
        // 1. Symlink to a valid 0600 info file -> rejected with .symlink.
        let realTarget = directory.appendingPathComponent("real-target.json")
        let validData = try JSONSerialization.data(withJSONObject: [
            "url": "http://127.0.0.1:8888/", "hostname": "127.0.0.1", "port": 8888,
            "token": "t", "root_dir": "/Users/me", "pid": 1001, "ganymede_version": "0.18.0",
        ])
        try validData.write(to: realTarget)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realTarget.path)
        let symlinkFile = directory.appendingPathComponent("jpserver-1001.json")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: realTarget)

        // 2. Group/world-readable permissions (0644, 0640) -> .insecurePermissions.
        let worldReadable = try writeInfo(pid: 1002, port: 8889, permissions: 0o644)
        let groupReadable = try writeInfo(pid: 1003, port: 8890, permissions: 0o640)

        // 3. Oversize file (> 64 KiB) -> .fileTooLarge.
        let oversize = directory.appendingPathComponent("jpserver-1004.json")
        let largeData = Data(repeating: UInt8(ascii: " "), count: Int(MenuBarServerDiscovery.maxInfoFileBytes) + 1)
        try largeData.write(to: oversize)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: oversize.path)

        // 4. Directory masquerading as jpserver-*.json -> .notRegularFile.
        let dirAsFile = directory.appendingPathComponent("jpserver-1005.json")
        try FileManager.default.createDirectory(
            at: dirAsFile, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        var probe = FakeProbe()
        probe.running = [1001, 1002, 1003, 1004, 1005]
        probe.listeners = [
            1001: [("127.0.0.1", 8888)],
            1002: [("127.0.0.1", 8889)],
            1003: [("127.0.0.1", 8890)],
        ]

        let result = MenuBarServerDiscovery(probe: probe).scan(in: directory, homeDirectory: home)
        XCTAssertNil(result.primaryBackground)
        XCTAssertEqual(result.otherServers, [])

        let reasonsByName = Dictionary(uniqueKeysWithValues: result.rejected.map {
            ($0.file.lastPathComponent, $0.reason)
        })
        XCTAssertEqual(reasonsByName[symlinkFile.lastPathComponent], .symlink)
        XCTAssertEqual(reasonsByName[worldReadable.lastPathComponent], .insecurePermissions)
        XCTAssertEqual(reasonsByName[groupReadable.lastPathComponent], .insecurePermissions)
        XCTAssertEqual(reasonsByName[oversize.lastPathComponent], .fileTooLarge)
        XCTAssertEqual(reasonsByName[dirAsFile.lastPathComponent], .notRegularFile)

        // 5. Wrong owner UID check via SystemMenuBarFileSystem(expectedUID:).
        let ownedFile = try writeInfo(pid: 1006, port: 8891, permissions: 0o600)
        let wrongOwnerFS = SystemMenuBarFileSystem(expectedUID: getuid() &+ 1)
        if case .failure(let reason) = wrongOwnerFS.readPrivateInfoFile(at: ownedFile) {
            XCTAssertEqual(reason, .wrongOwner)
        } else {
            XCTFail("expected .wrongOwner rejection")
        }
    }

    // MARK: Non-Ganymede, embedded app, dead PID, wildcard, non-loopback, and socket mismatch

    func testDiscoveryRejectsNonGanymedeEmbeddedDeadWildcardNonLoopbackAndUnbound() throws {
        // Plain jupyter_server (no ganymede_version) -> .notGanymede.
        let jupyter = try writeInfo(pid: 2001, port: 8881, version: nil)
        // Ganymede.app embedded server -> .appEmbeddedServer.
        let embedded = try writeInfo(pid: 2002, port: 8882, extra: [AppMCP.appMarker: true])
        // Dead PID -> .deadProcess.
        let dead = try writeInfo(pid: 2003, port: 8883)
        // Wildcard hostname -> .wildcardBind.
        let wildcardHost = try writeInfo(pid: 2004, port: 8884, url: "http://localhost:8884/", hostname: "0.0.0.0")
        // Wildcard listening socket -> .wildcardBind.
        let wildcardSocket = try writeInfo(pid: 2005, port: 8885)
        // Non-loopback IP -> .nonLoopbackAddress.
        let nonLoopback = try writeInfo(pid: 2006, port: 8886, url: "http://192.168.1.10:8886/", hostname: "192.168.1.10")
        // Socket-owner mismatch -> .notListening.
        let notListening = try writeInfo(pid: 2007, port: 8887)
        // URL carrying userinfo -> .incompleteServerInfo.
        let userinfo = try writeInfo(pid: 2008, port: 8888, url: "http://user:pass@127.0.0.1:8888/")
        // URL omitting explicit port -> .incompleteServerInfo.
        let missingURLPort = try writeInfo(pid: 2009, port: 8889, url: "http://127.0.0.1/")

        var probe = FakeProbe()
        probe.running = [2001, 2002, 2004, 2005, 2006, 2007, 2008, 2009]
        probe.listeners = [
            2001: [("127.0.0.1", 8881)],
            2002: [("127.0.0.1", 8882)],
            2004: [("0.0.0.0", 8884)],
            2005: [("0.0.0.0", 8885)],
            2006: [("192.168.1.10", 8886)],
            2007: [("127.0.0.1", 9999)],
            2008: [("127.0.0.1", 8888)],
            2009: [("127.0.0.1", 8889)],
        ]

        let result = MenuBarServerDiscovery(probe: probe).scan(in: directory, homeDirectory: home)
        XCTAssertNil(result.primaryBackground)
        XCTAssertEqual(result.otherServers, [])

        let reasons = Dictionary(uniqueKeysWithValues: result.rejected.map {
            ($0.file.lastPathComponent, $0.reason)
        })
        XCTAssertEqual(reasons[jupyter.lastPathComponent], .notGanymede)
        XCTAssertEqual(reasons[embedded.lastPathComponent], .appEmbeddedServer)
        XCTAssertEqual(reasons[dead.lastPathComponent], .deadProcess)
        XCTAssertEqual(reasons[wildcardHost.lastPathComponent], .wildcardBind)
        XCTAssertEqual(reasons[wildcardSocket.lastPathComponent], .wildcardBind)
        XCTAssertEqual(reasons[nonLoopback.lastPathComponent], .nonLoopbackAddress)
        XCTAssertEqual(reasons[notListening.lastPathComponent], .notListening)
        XCTAssertEqual(reasons[userinfo.lastPathComponent], .incompleteServerInfo)
        XCTAssertEqual(reasons[missingURLPort.lastPathComponent], .incompleteServerInfo)
    }

    // MARK: Primary LaunchAgent vs Other Servers disambiguation

    func testExplicitBackgroundRoleWinsOverManualBundledServer() throws {
        try writeInfo(pid: 3001, port: 8888, rootDir: "/Users/me", role: "background")
        try writeInfo(pid: 3002, port: 8891, rootDir: "/Users/me/src/fremont")

        var probe = FakeProbe()
        probe.running = [3001, 3002]
        probe.paths = [3001: helperPath, 3002: helperPath]
        probe.signatures = [3001: (team, helper), 3002: (team, helper)]
        probe.listeners = [
            3001: [("127.0.0.1", 8888)],
            3002: [("127.0.0.1", 8891)],
        ]
        probe.parentPIDs = [3001: 1, 3002: 500]

        let result = MenuBarServerDiscovery(probe: probe).scan(
            in: directory, preferredRoot: URL(fileURLWithPath: "/Users/me/src/fremont"), homeDirectory: home
        )
        XCTAssertEqual(result.primaryBackground?.pid, 3001)
        XCTAssertEqual(result.primaryBackground?.kind, .primaryBackground)
        XCTAssertEqual(result.primaryBackground?.isVerifiedBundled, true)
        XCTAssertEqual(result.otherServers.map(\.pid), [3002])
        XCTAssertEqual(result.otherServers.first?.kind, .otherLocal)
        XCTAssertEqual(result.otherServers.first?.menuTitle(homeDirectory: home), "fremont (:8891)")
        XCTAssertEqual(result.otherServers.first?.subtitle(homeDirectory: home), "~/src/fremont · v0.18.0")
    }

    func testLaunchdParentPIDDisambiguatesPrimaryFromManualBundledAndExternalServers() throws {
        // 4001: LaunchAgent bundled helper (PPID 1, no explicit role yet)
        try writeInfo(pid: 4001, port: 8888, rootDir: "/Users/me", version: "0.18.0")
        // 4002: Manually started ~/.local/bin/ganymede (same bundled helper, shell PPID 500)
        try writeInfo(pid: 4002, port: 8891, rootDir: "/Users/me/src/fremont", version: "0.18.0")
        // 4003: Homebrew / cargo ganymede serve (different path & unsigned/other signature)
        try writeInfo(pid: 4003, port: 8892, rootDir: "/Users/me/src/alpha", version: "0.17.5")
        // 4004: Outdated bundled helper (version mismatch)
        try writeInfo(pid: 4004, port: 8893, rootDir: "/Users/me/src/legacy", version: "0.17.0")

        // Valid 0600 companion open.html for 4002; insecure 0644 companion for 4003.
        let goodOpen = directory.appendingPathComponent("jpserver-4002-open.html")
        try Data("<html>ok</html>".utf8).write(to: goodOpen)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: goodOpen.path)

        let badOpen = directory.appendingPathComponent("jpserver-4003-open.html")
        try Data("<html>world-readable</html>".utf8).write(to: badOpen)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: badOpen.path)

        var probe = FakeProbe()
        probe.running = [4001, 4002, 4003, 4004]
        probe.paths = [
            4001: helperPath,
            4002: helperPath,
            4003: "/opt/homebrew/bin/ganymede",
            4004: helperPath,
        ]
        probe.signatures = [
            4001: (team, helper),
            4002: (team, helper),
            4004: (team, helper),
        ]
        probe.listeners = [
            4001: [("127.0.0.1", 8888)],
            4002: [("127.0.0.1", 8891)],
            4003: [("127.0.0.1", 8892)],
            4004: [("127.0.0.1", 8893)],
        ]
        probe.parentPIDs = [4001: 1, 4002: 500, 4003: 500, 4004: 1]

        let result = MenuBarServerDiscovery(probe: probe).scan(in: directory, homeDirectory: home)

        XCTAssertEqual(result.primaryBackground?.pid, 4001)
        XCTAssertEqual(result.mismatchedBundled.map(\.pid), [4004])

        // Other servers are sorted alphabetically by displayName: alpha, fremont, legacy.
        XCTAssertEqual(result.otherServers.map(\.pid), [4003, 4002, 4004])

        let alpha = result.otherServers[0]
        XCTAssertFalse(alpha.isVerifiedBundled)
        XCTAssertFalse(alpha.isVersionMismatched)
        XCTAssertNil(alpha.openHTMLURL) // 0644 companion rejected

        let fremont = result.otherServers[1]
        XCTAssertTrue(fremont.isVerifiedBundled)
        XCTAssertFalse(fremont.isVersionMismatched)
        XCTAssertEqual(fremont.openHTMLURL?.resolvingSymlinksInPath(), goodOpen.resolvingSymlinksInPath())

        let legacy = result.otherServers[2]
        XCTAssertFalse(legacy.isVerifiedBundled)
        XCTAssertTrue(legacy.isVersionMismatched)
        XCTAssertEqual(
            legacy.subtitle(homeDirectory: home, bundledVersion: "0.18.0"),
            "~/src/legacy · v0.17.0 (app v0.18.0)"
        )
    }

    func testManualBundledServerAloneWithShellPPIDStaysInOtherServers() throws {
        try writeInfo(pid: 5001, port: 8891, rootDir: "/Users/me/src/fremont")

        var probe = FakeProbe()
        probe.running = [5001]
        probe.paths = [5001: helperPath]
        probe.signatures = [5001: (team, helper)]
        probe.listeners = [5001: [("127.0.0.1", 8891)]]
        probe.parentPIDs = [5001: 777] // User shell, not launchd (1)

        let result = MenuBarServerDiscovery(probe: probe).scan(in: directory, homeDirectory: home)
        XCTAssertNil(result.primaryBackground)
        XCTAssertEqual(result.otherServers.map(\.pid), [5001])
    }

    func testNilParentPIDFallsBackToPrimaryServerSelection() throws {
        try writeInfo(pid: 6001, port: 8888, rootDir: "/Users/me")

        var probe = FakeProbe()
        probe.running = [6001]
        probe.paths = [6001: helperPath]
        probe.signatures = [6001: (team, helper)]
        probe.listeners = [6001: [("127.0.0.1", 8888)]]
        // parentPIDs left empty -> returns nil

        let result = MenuBarServerDiscovery(probe: probe).scan(in: directory, homeDirectory: home)
        XCTAssertEqual(result.primaryBackground?.pid, 6001)
        XCTAssertEqual(result.otherServers, [])
    }

    func testIPv6LoopbackOtherServerIsAccepted() throws {
        try writeInfo(
            pid: 7001, port: 8895,
            url: "http://[::1]:8895/", hostname: "::1",
            rootDir: "/Users/me/src/ipv6", token: ""
        )

        var probe = FakeProbe()
        probe.running = [7001]
        probe.listeners = [7001: [("::1", 8895)]]

        let result = MenuBarServerDiscovery(probe: probe).scan(in: directory, homeDirectory: home)
        XCTAssertNil(result.primaryBackground)
        XCTAssertEqual(result.otherServers.map(\.pid), [7001])
        XCTAssertEqual(result.otherServers.first?.endpoint.token, "")
    }

    // MARK: System probe helpers

    func testSystemProbeParentPIDMatchesCurrentProcessParent() {
        let probe = SystemThisMacProbe(bundledTool: nil)
        XCTAssertEqual(probe.parentPID(of: getpid()), getppid())
        XCTAssertNil(probe.parentPID(of: 0))
    }

    func testEnclosingAppBundledToolResolvesFromMainAppAndNestedHelper() throws {
        let appRoot = directory.appendingPathComponent("Ganymede.app", isDirectory: true)
        let helpersDir = appRoot.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let helperApp = helpersDir.appendingPathComponent("GanymedeMenuBar.app", isDirectory: true)
        try FileManager.default.createDirectory(at: helperApp, withIntermediateDirectories: true)

        let cli = helpersDir.appendingPathComponent("ganymede")
        try Data("#!/bin/sh\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)

        XCTAssertEqual(SystemThisMacProbe.enclosingAppBundledTool(for: appRoot), cli.standardizedFileURL)
        XCTAssertEqual(SystemThisMacProbe.enclosingAppBundledTool(for: helperApp), cli.standardizedFileURL)
        XCTAssertNil(SystemThisMacProbe.enclosingAppBundledTool(for: directory))
    }
}
#endif
