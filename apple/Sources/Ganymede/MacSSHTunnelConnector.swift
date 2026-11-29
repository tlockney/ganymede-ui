#if os(macOS)
import Darwin
import Foundation

/// Opens SSH tunnel sessions on macOS using `/usr/bin/ssh` in ControlMaster
/// mode (#707): one SSH connection runs discovery (`ganymede info`), optional
/// auto-start (`ganymede serve`), and the local `127.0.0.1` port forward (`-O
/// forward -L`), respecting `~/.ssh/config`, the SSH agent, `ProxyJump`, and
/// `known_hosts`.
struct MacSSHTunnelConnector: SSHTunnelConnector {
    static let sshExecutable = "/usr/bin/ssh"

    let executable: String

    init(executable: String = MacSSHTunnelConnector.sshExecutable) {
        self.executable = executable
    }

    func openSession(config: SSHTunnelConfig) async throws -> any SSHTunnelSession {
        guard config.isValid else {
            throw SSHTunnelError.invalidConfig("Invalid SSH host, user, port, or start folder.")
        }
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw SSHTunnelError.connectionFailed("\(executable) is not available.")
        }
        let controlPath = try Self.makeControlSocketPath(remoteID: config.remoteID)
        let session = MacSSHTunnelSession(
            executable: executable,
            config: config,
            controlPath: controlPath
        )
        do {
            try await session.startMaster()
            return session
        } catch {
            session.close()
            throw error
        }
    }

    // MARK: - Argument builders (pure, tested directly)

    /// Arguments for the persistent ControlMaster process (`ssh -M -N`).
    /// Explicitly disables `ControlPersist`, sets `BatchMode=yes` so ssh never
    /// hangs waiting for interactive prompts, clears config-file forwardings
    /// during startup, and configures keepalives so dead links exit promptly.
    static func masterArguments(config: SSHTunnelConfig, controlPath: String) throws -> [String] {
        guard config.isValid else {
            throw SSHTunnelError.invalidConfig("Invalid SSH host, user, or port.")
        }
        guard !controlPath.isEmpty, !controlPath.contains("\0") else {
            throw SSHTunnelError.invalidConfig("Invalid control socket path.")
        }
        var args = [
            "-M", "-N", "-T",
            "-o", "ControlMaster=yes",
            "-o", "ControlPath=\(controlPath)",
            "-o", "ControlPersist=no",
            "-o", "BatchMode=yes",
            "-o", "ClearAllForwardings=yes",
            "-o", "RequestTTY=no",
            "-o", "RemoteCommand=none",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
        ]
        args += targetArguments(config)
        return args
    }

    /// Arguments to execute a fixed command over the existing ControlMaster.
    static func execArguments(
        config: SSHTunnelConfig, controlPath: String, command: String
    ) throws -> [String] {
        guard config.isValid else {
            throw SSHTunnelError.invalidConfig("Invalid SSH host, user, or port.")
        }
        var args = [
            "-T",
            "-S", controlPath,
            "-o", "ControlMaster=no",
            "-o", "ControlPersist=no",
            "-o", "BatchMode=yes",
            "-o", "RequestTTY=no",
            "-o", "RemoteCommand=none",
        ]
        args += targetArguments(config)
        args.append(command)
        return args
    }

    /// Arguments to add a local `127.0.0.1` port forward on the existing
    /// ControlMaster (`-O forward -L 127.0.0.1:<local>:<remote>:<port>`).
    /// Always binds strictly to `127.0.0.1` and only forwards to loopback.
    static func forwardArguments(
        config: SSHTunnelConfig,
        controlPath: String,
        localPort: Int,
        remoteHost: String,
        remotePort: Int
    ) throws -> [String] {
        guard config.isValid else {
            throw SSHTunnelError.invalidConfig("Invalid SSH host, user, or port.")
        }
        guard (1...65535).contains(localPort) else {
            throw SSHTunnelError.forwardingFailed("Invalid local port \(localPort).")
        }
        guard (1...65535).contains(remotePort) else {
            throw SSHTunnelError.forwardingFailed("Invalid remote port \(remotePort).")
        }
        guard let normalizedRemote = SSHTunnelDiscovery.normalizeLoopbackHost(remoteHost) else {
            throw SSHTunnelError.nonLoopbackServer(remoteHost)
        }
        let remoteSpec = normalizedRemote == "::1" ? "[::1]:\(remotePort)" : "127.0.0.1:\(remotePort)"
        let forwardSpec = "127.0.0.1:\(localPort):\(remoteSpec)"
        var args = [
            "-S", controlPath,
            "-O", "forward",
            "-o", "ControlMaster=no",
            "-o", "ControlPersist=no",
            "-o", "BatchMode=yes",
            "-o", "ClearAllForwardings=no",
            "-o", "ExitOnForwardFailure=yes",
            "-L", forwardSpec,
        ]
        args += targetArguments(config)
        return args
    }

    /// Arguments for `-O check` or `-O exit` on the ControlMaster.
    static func controlArguments(
        config: SSHTunnelConfig, controlPath: String, controlCommand: String
    ) throws -> [String] {
        guard config.isValid else {
            throw SSHTunnelError.invalidConfig("Invalid SSH host, user, or port.")
        }
        var args = [
            "-S", controlPath,
            "-O", controlCommand,
            "-o", "ControlMaster=no",
            "-o", "ControlPersist=no",
            "-o", "BatchMode=yes",
        ]
        args += targetArguments(config)
        return args
    }

    private static func targetArguments(_ config: SSHTunnelConfig) -> [String] {
        var args: [String] = []
        if let port = config.port { args += ["-p", String(port)] }
        if !config.user.isEmpty { args += ["-l", config.user] }
        args += ["--", config.host]
        return args
    }

    /// Picks an unused ephemeral port strictly on `127.0.0.1` (`INADDR_LOOPBACK`).
    static func allocateLoopbackPort() throws -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw SSHTunnelError.forwardingFailed("Could not create local loopback socket.")
        }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw SSHTunnelError.forwardingFailed("Could not bind a local 127.0.0.1 port.")
        }

        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &length)
            }
        }
        guard nameResult == 0 else {
            throw SSHTunnelError.forwardingFailed("Could not read allocated local loopback port.")
        }
        let port = Int(UInt16(bigEndian: bound.sin_port))
        guard (1...65535).contains(port) else {
            throw SSHTunnelError.forwardingFailed("Allocated local port was out of range.")
        }
        return port
    }

    /// Creates an owner-only (`0700`) directory and returns a unique Unix
    /// socket path guaranteed to fit within macOS's 104-byte `sun_path` limit.
    static func makeControlSocketPath(remoteID: UUID) throws -> String {
        let suffix = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        let filename = "g-\(suffix).sock"
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gny-ssh", isDirectory: true)
        let candidateDir: URL
        if tempDir.path.utf8.count + 1 + filename.utf8.count <= 96 {
            candidateDir = tempDir
        } else {
            candidateDir = URL(fileURLWithPath: "/tmp/gny-ssh-\(getuid())", isDirectory: true)
        }
        try ensurePrivateDirectory(candidateDir)
        let fullPath = candidateDir.appendingPathComponent(filename).path
        guard fullPath.utf8.count <= 100 else {
            throw SSHTunnelError.connectionFailed("SSH control socket path exceeds Unix socket limit.")
        }
        return fullPath
    }

    private static func ensurePrivateDirectory(_ dir: URL) throws {
        var st = stat()
        if lstat(dir.path, &st) == 0 {
            let isDirectory = (st.st_mode & S_IFMT) == S_IFDIR
            guard isDirectory, st.st_uid == getuid() else {
                throw SSHTunnelError.connectionFailed("Refusing unsafe SSH control socket directory.")
            }
            if (st.st_mode & 0o777) != 0o700 {
                _ = chmod(dir.path, 0o700)
            }
            return
        }
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(dir.path, 0o700)
    }
}

/// One live macOS OpenSSH ControlMaster session.
private final class MacSSHTunnelSession: SSHTunnelSession, @unchecked Sendable {
    private let executable: String
    private let config: SSHTunnelConfig
    private let controlPath: String
    private let lock = NSLock()
    private var masterProcess: Process?
    private var stderrBuffer = Data()
    private var closed = false
    private var ready = false
    private var disconnectHandler: (@Sendable (String?) -> Void)?

    var onDisconnect: (@Sendable (String?) -> Void)? {
        get { lock.withLock { disconnectHandler } }
        set { lock.withLock { disconnectHandler = newValue } }
    }

    init(executable: String, config: SSHTunnelConfig, controlPath: String) {
        self.executable = executable
        self.config = config
        self.controlPath = controlPath
    }

    deinit {
        close()
    }

    func startMaster() async throws {
        let args = try MacSSHTunnelConnector.masterArguments(config: config, controlPath: controlPath)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        process.standardError = stderrPipe

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.appendStderr(chunk)
        }

        process.terminationHandler = { [weak self] proc in
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            self?.masterExited(status: proc.terminationStatus)
        }

        lock.withLock { masterProcess = process }
        do {
            try process.run()
        } catch {
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw SSHTunnelError.connectionFailed("Could not launch ssh: \(error.localizedDescription)")
        }

        // Wait until `-O check` succeeds or the master exits (up to 20s).
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        let checkArgs = try MacSSHTunnelConnector.controlArguments(
            config: config, controlPath: controlPath, controlCommand: "check"
        )
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if !process.isRunning {
                let detail = currentStderrSummary()
                throw SSHTunnelError.connectionFailed(
                    detail.isEmpty ? "ssh exited with status \(process.terminationStatus)." : detail
                )
            }
            if FileManager.default.fileExists(atPath: controlPath) {
                let check = try await runSubprocess(arguments: checkArgs, timeout: .seconds(5))
                if check.exitCode == 0 {
                    lock.withLock { ready = true }
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let detail = currentStderrSummary()
        throw SSHTunnelError.connectionFailed(
            detail.isEmpty ? "Timed out waiting for SSH connection to \(config.host)." : detail
        )
    }

    func exec(_ command: String) async throws -> SSHTunnelExecResult {
        guard !isClosed else {
            throw SSHTunnelError.disconnected("SSH session closed.")
        }
        let args = try MacSSHTunnelConnector.execArguments(
            config: config, controlPath: controlPath, command: command
        )
        return try await runSubprocess(arguments: args, timeout: .seconds(20))
    }

    func startForward(remoteHost: String, remotePort: Int) async throws -> Int {
        guard !isClosed else {
            throw SSHTunnelError.disconnected("SSH session closed.")
        }
        var lastError = ""
        for _ in 0..<5 {
            try Task.checkCancellation()
            let localPort = try MacSSHTunnelConnector.allocateLoopbackPort()
            let args = try MacSSHTunnelConnector.forwardArguments(
                config: config,
                controlPath: controlPath,
                localPort: localPort,
                remoteHost: remoteHost,
                remotePort: remotePort
            )
            let result = try await runSubprocess(arguments: args, timeout: .seconds(10))
            if result.exitCode == 0 {
                return localPort
            }
            lastError = SSHTunnelDiscovery.scrub(result.stderr)
            let lower = result.stderr.lowercased()
            if lower.contains("address already in use") || lower.contains("port forwarding failed") {
                continue
            }
            break
        }
        throw SSHTunnelError.forwardingFailed(lastError)
    }

    func close() {
        let process: Process? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            disconnectHandler = nil
            let p = masterProcess
            masterProcess = nil
            return p
        }
        if let process, process.isRunning {
            process.terminate()
        }
        try? FileManager.default.removeItem(atPath: controlPath)
    }

    private var isClosed: Bool { lock.withLock { closed } }

    private func appendStderr(_ chunk: Data) {
        lock.withLock {
            guard stderrBuffer.count < 8192 else { return }
            let remaining = 8192 - stderrBuffer.count
            stderrBuffer.append(chunk.prefix(remaining))
        }
    }

    private func currentStderrSummary() -> String {
        let data = lock.withLock { stderrBuffer }
        return SSHTunnelDiscovery.scrub(String(decoding: data, as: UTF8.self))
    }

    private func masterExited(status: Int32) {
        let handler: (@Sendable (String?) -> Void)? = lock.withLock {
            guard !closed, ready else { return nil }
            closed = true
            let h = disconnectHandler
            disconnectHandler = nil
            masterProcess = nil
            return h
        }
        try? FileManager.default.removeItem(atPath: controlPath)
        guard let handler else { return }
        let detail = currentStderrSummary()
        let reason = detail.isEmpty
            ? "SSH tunnel ended (status \(status))."
            : detail
        handler(reason)
    }

    private func runSubprocess(
        arguments: [String], timeout: Duration
    ) async throws -> SSHTunnelExecResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [executable] in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                let maxBytes = 1_048_576
                let ioLock = NSLock()
                var outData = Data()
                var errData = Data()

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else {
                        handle.readabilityHandler = nil
                        return
                    }
                    ioLock.withLock {
                        if outData.count < maxBytes {
                            outData.append(chunk.prefix(maxBytes - outData.count))
                        }
                    }
                }
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else {
                        handle.readabilityHandler = nil
                        return
                    }
                    ioLock.withLock {
                        if errData.count < 65_536 {
                            errData.append(chunk.prefix(65_536 - errData.count))
                        }
                    }
                }

                let doneLock = NSLock()
                var finished = false
                let timeoutWork = DispatchWorkItem {
                    let shouldKill = doneLock.withLock { !finished }
                    if shouldKill, process.isRunning {
                        process.terminate()
                    }
                }

                do {
                    try process.run()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: SSHTunnelError.connectionFailed(error.localizedDescription))
                    return
                }

                let timeoutSeconds = Double(timeout.components.seconds)
                    + Double(timeout.components.attoseconds) / 1e18
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + max(1.0, timeoutSeconds),
                    execute: timeoutWork
                )

                process.waitUntilExit()
                timeoutWork.cancel()
                doneLock.withLock { finished = true }

                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                let tailOut = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                let tailErr = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                let (stdoutBytes, stderrBytes): (Data, Data) = ioLock.withLock {
                    if !tailOut.isEmpty, outData.count < maxBytes {
                        outData.append(tailOut.prefix(maxBytes - outData.count))
                    }
                    if !tailErr.isEmpty, errData.count < 65_536 {
                        errData.append(tailErr.prefix(65_536 - errData.count))
                    }
                    return (outData, errData)
                }

                let result = SSHTunnelExecResult(
                    exitCode: Int(process.terminationStatus),
                    stdout: String(decoding: stdoutBytes, as: UTF8.self),
                    stderr: String(decoding: stderrBytes, as: UTF8.self)
                )
                continuation.resume(returning: result)
            }
        }
    }
}
#endif
