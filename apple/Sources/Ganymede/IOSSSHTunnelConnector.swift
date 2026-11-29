#if os(iOS)
import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// Opens SSH tunnel sessions on iPad and iPhone using `swift-nio-ssh`, reusing
/// the app's keychain ed25519 key (`SSHKeyStore`), host-key TOFU (`HostKeyStore`),
/// and `SSHSignIn` policy (trying `none` for Tailscale SSH before the key) (#707).
///
/// Discovery (`exec`) and local loopback TCP forwarding (`direct-tcpip` bound
/// strictly to `127.0.0.1:0`) share one SSH connection.
final class IOSSSHTunnelConnector: SSHTunnelConnector, @unchecked Sendable {
    private let keyProvider: @MainActor @Sendable () -> Curve25519.Signing.PrivateKey?
    private let hostKeys: HostKeyStore

    init(
        keyProvider: @escaping @MainActor @Sendable () -> Curve25519.Signing.PrivateKey?,
        hostKeys: HostKeyStore
    ) {
        self.keyProvider = keyProvider
        self.hostKeys = hostKeys
    }

    func openSession(config: SSHTunnelConfig) async throws -> any SSHTunnelSession {
        guard config.isValid else {
            throw SSHTunnelError.invalidConfig("Invalid SSH host, user, port, or start folder.")
        }
        guard !config.user.isEmpty else {
            throw SSHTunnelError.invalidConfig("Set an SSH user in Settings › Remotes.")
        }
        let key = await MainActor.run { keyProvider() }
        let sshKey = key.map { NIOSSHPrivateKey(ed25519Key: $0) }
        let problem = TunnelProblem()
        let user = config.user
        let remoteID = config.remoteID
        let hostKeys = self.hostKeys
        let port = config.port ?? 22

        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.seconds(15))
            .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_KEEPALIVE), value: 1)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let refuse = { channel.close(promise: nil) }
                    let auth = TunnelSignInOffers(
                        user: user, key: sshKey, problem: problem, refuse: refuse
                    )
                    let hosts = TunnelHostKeyCheck(
                        remote: remoteID, store: hostKeys, problem: problem, refuse: refuse
                    )
                    let ssh = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hosts)),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(ssh)
                    try channel.pipeline.syncOperations.addHandler(TunnelCloseOnError(problem: problem))
                }
            }

        do {
            let channel = try await bootstrap.connect(host: config.host, port: port).get()
            return IOSSSHTunnelSession(channel: channel, problem: problem)
        } catch {
            let message = problem.value ?? "Could not connect to \(config.host): \(error)"
            throw SSHTunnelError.connectionFailed(SSHTunnelDiscovery.scrub(message))
        }
    }
}

/// One live iOS `swift-nio-ssh` session supporting both `exec` channels and a
/// local `127.0.0.1:0` `direct-tcpip` port forward on the same SSH connection.
private final class IOSSSHTunnelSession: SSHTunnelSession, @unchecked Sendable {
    private let channel: Channel
    private let problem: TunnelProblem
    private let lock = NSLock()
    private var serverChannel: Channel?
    private var closed = false
    private var disconnectHandler: (@Sendable (String?) -> Void)?

    var onDisconnect: (@Sendable (String?) -> Void)? {
        get { lock.withLock { disconnectHandler } }
        set { lock.withLock { disconnectHandler = newValue } }
    }

    init(channel: Channel, problem: TunnelProblem) {
        self.channel = channel
        self.problem = problem
        channel.closeFuture.whenComplete { [weak self] _ in
            self?.handleParentClosed()
        }
    }

    deinit {
        close()
    }

    func exec(_ command: String) async throws -> SSHTunnelExecResult {
        guard !isClosed else {
            throw SSHTunnelError.disconnected("SSH session closed.")
        }
        let channel = self.channel
        let problem = self.problem
        return try await channel.eventLoop.flatSubmit {
            let resultPromise = channel.eventLoop.makePromise(of: SSHTunnelExecResult.self)
            var completed = false
            func complete(_ outcome: Result<SSHTunnelExecResult, Error>) {
                guard !completed else { return }
                completed = true
                resultPromise.completeWith(outcome)
            }

            let timeout = channel.eventLoop.scheduleTask(in: .seconds(30)) {
                problem.set("Timed out waiting for SSH command to finish.")
                complete(.failure(SSHTunnelError.connectionFailed(problem.value ?? "SSH command timed out.")))
                channel.close(promise: nil)
            }
            resultPromise.futureResult.whenComplete { _ in timeout.cancel() }

            channel.closeFuture.whenComplete { _ in
                let message = problem.value ?? "Disconnected."
                complete(.failure(SSHTunnelError.connectionFailed(SSHTunnelDiscovery.scrub(message))))
            }

            do {
                let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let childPromise = channel.eventLoop.makePromise(of: Channel.self)
                childPromise.futureResult.whenFailure { error in
                    let message = problem.value ?? "SSH session error: \(error)"
                    complete(.failure(SSHTunnelError.connectionFailed(SSHTunnelDiscovery.scrub(message))))
                }
                ssh.createChannel(childPromise, channelType: .session) { child, type in
                    guard case .session = type else {
                        return child.eventLoop.makeFailedFuture(
                            SSHTunnelError.connectionFailed("Unexpected SSH channel type.")
                        )
                    }
                    return child.eventLoop.makeCompletedFuture {
                        try child.pipeline.syncOperations.addHandler(
                            TunnelExecHandler(command: command, problem: problem, complete: complete)
                        )
                    }
                }
            } catch {
                complete(.failure(SSHTunnelError.connectionFailed(SSHTunnelDiscovery.scrub("\(error)"))))
            }
            return resultPromise.futureResult
        }.get()
    }

    func startForward(remoteHost: String, remotePort: Int) async throws -> Int {
        guard !isClosed else {
            throw SSHTunnelError.disconnected("SSH session closed.")
        }
        guard (1...65535).contains(remotePort) else {
            throw SSHTunnelError.forwardingFailed("Invalid remote port \(remotePort).")
        }
        guard let targetHost = SSHTunnelDiscovery.normalizeLoopbackHost(remoteHost) else {
            throw SSHTunnelError.nonLoopbackServer(remoteHost)
        }

        // Bind ServerBootstrap on the EXACT same EventLoop as `sshChannel` so
        // `TunnelGlueHandler` pairs share one EventLoop with zero cross-thread races.
        let loop = channel.eventLoop
        let sshChannel = channel
        let bootstrap = ServerBootstrap(group: loop, childGroup: loop)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { inboundChannel in
                guard sshChannel.isActive else {
                    return inboundChannel.eventLoop.makeFailedFuture(
                        SSHTunnelError.disconnected("SSH tunnel is closed.")
                    )
                }
                let sshHandler: NIOSSHHandler
                do {
                    sshHandler = try sshChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                } catch {
                    return inboundChannel.eventLoop.makeFailedFuture(error)
                }
                let fallbackOriginator = try? SocketAddress(ipAddress: "127.0.0.1", port: 0)
                guard let originator = inboundChannel.remoteAddress ?? fallbackOriginator else {
                    return inboundChannel.eventLoop.makeFailedFuture(
                        SSHTunnelError.forwardingFailed("Missing local socket address.")
                    )
                }
                let direct = SSHChannelType.DirectTCPIP(
                    targetHost: targetHost,
                    targetPort: remotePort,
                    originatorAddress: originator
                )
                let childPromise = loop.makePromise(of: Channel.self)
                sshHandler.createChannel(childPromise, channelType: .directTCPIP(direct)) { child, type in
                    guard case .directTCPIP = type else {
                        return child.eventLoop.makeFailedFuture(
                            SSHTunnelError.forwardingFailed("Unexpected direct-tcpip channel type.")
                        )
                    }
                    return child.eventLoop.makeCompletedFuture {
                        let (sshGlue, localGlue) = TunnelGlueHandler.matchedPair()
                        try child.pipeline.syncOperations.addHandler(SSHDataWrapperHandler())
                        try child.pipeline.syncOperations.addHandler(sshGlue)
                        try inboundChannel.pipeline.syncOperations.addHandler(localGlue)
                    }
                }
                return childPromise.futureResult.map { _ in () }
            }

        let listener: Channel
        do {
            // Strictly loopback `127.0.0.1` on an ephemeral port (`0`).
            listener = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        } catch {
            throw SSHTunnelError.forwardingFailed("Could not bind local 127.0.0.1 listener: \(error)")
        }

        guard let localAddress = listener.localAddress,
              localAddress.ipAddress == "127.0.0.1",
              let localPort = localAddress.port,
              (1...65535).contains(localPort)
        else {
            listener.close(promise: nil)
            throw SSHTunnelError.forwardingFailed("Local listener did not bind a valid 127.0.0.1 port.")
        }

        let shouldCloseListener: Bool = lock.withLock {
            if closed { return true }
            serverChannel?.close(promise: nil)
            serverChannel = listener
            return false
        }
        if shouldCloseListener {
            listener.close(promise: nil)
            throw SSHTunnelError.disconnected("SSH session closed while binding forward.")
        }
        return localPort
    }

    func close() {
        let listener: Channel? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            disconnectHandler = nil
            let existing = serverChannel
            serverChannel = nil
            return existing
        }
        listener?.close(promise: nil)
        channel.close(promise: nil)
    }

    private var isClosed: Bool { lock.withLock { closed } }

    private func handleParentClosed() {
        let (listener, handler): (Channel?, (@Sendable (String?) -> Void)?) = lock.withLock {
            let l = serverChannel
            serverChannel = nil
            guard !closed else { return (l, nil) }
            closed = true
            let h = disconnectHandler
            disconnectHandler = nil
            return (l, h)
        }
        listener?.close(promise: nil)
        if let handler {
            let reason = problem.value.map { SSHTunnelDiscovery.scrub($0) }
            handler(reason)
        }
    }
}

private final class TunnelProblem: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: String?

    var value: String? { lock.withLock { reason } }

    func set(_ reason: String) {
        lock.withLock {
            if self.reason == nil { self.reason = reason }
        }
    }
}

/// Reuses `SSHSignIn.next` (none first for Tailscale SSH, then ed25519 key if configured).
private final class TunnelSignInOffers: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let user: String
    private let key: NIOSSHPrivateKey?
    private let problem: TunnelProblem
    private let refuse: () -> Void
    private var offered: [SSHSignIn.Offer] = []

    init(
        user: String,
        key: NIOSSHPrivateKey?,
        problem: TunnelProblem,
        refuse: @escaping () -> Void
    ) {
        self.user = user
        self.key = key
        self.problem = problem
        self.refuse = refuse
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let keysAccepted = availableMethods.contains(.publicKey)
        guard let next = SSHSignIn.next(offered: offered, keysAccepted: keysAccepted) else {
            problem.set(SSHSignIn.refusal(user: user, offered: offered))
            nextChallengePromise.succeed(nil)
            refuse()
            return
        }
        if next == .key, key == nil {
            problem.set(
                "No SSH key is configured for \(user). Generate or import one in Settings › Remotes, "
                    + "or check that Tailscale SSH allows \(user)."
            )
            nextChallengePromise.succeed(nil)
            refuse()
            return
        }
        offered.append(next)
        let offer: NIOSSHUserAuthenticationOffer.Offer
        switch next {
        case .none:
            offer = .none
        case .key:
            guard let key else {
                nextChallengePromise.succeed(nil)
                refuse()
                return
            }
            offer = .privateKey(.init(privateKey: key))
        }
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(username: user, serviceName: "", offer: offer)
        )
    }
}

/// Trust on first use against `HostKeyStore`, matching `SSHTerminalTransport`.
private final class TunnelHostKeyCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let remote: UUID
    private let store: HostKeyStore
    private let problem: TunnelProblem
    private let refuse: () -> Void

    init(
        remote: UUID,
        store: HostKeyStore,
        problem: TunnelProblem,
        refuse: @escaping () -> Void
    ) {
        self.remote = remote
        self.store = store
        self.problem = problem
        self.refuse = refuse
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let line = String(openSSHPublicKey: hostKey)
        switch store.check(line, for: remote) {
        case .known, .new:
            validationCompletePromise.succeed(())
        case .changed(let stored):
            let message = "The host key changed. It was \(HostKeyStore.fingerprint(stored)) and is now "
                + "\(HostKeyStore.fingerprint(line)). If you expected this, forget the old key in "
                + "the remote's settings."
            problem.set(message)
            validationCompletePromise.fail(SSHTunnelError.connectionFailed(message))
            refuse()
        }
    }
}

private final class TunnelCloseOnError: ChannelInboundHandler {
    typealias InboundIn = Any

    private let problem: TunnelProblem

    init(problem: TunnelProblem) {
        self.problem = problem
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        problem.set("The SSH connection failed: \(error)")
        context.close(promise: nil)
    }
}

/// Executes one non-interactive command over an SSH session channel and
/// collects bounded stdout, stderr, and exit status.
private final class TunnelExecHandler: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private static let maxStdoutBytes = 1_048_576
    private static let maxStderrBytes = 65_536

    private let command: String
    private let problem: TunnelProblem
    private var complete: ((Result<SSHTunnelExecResult, Error>) -> Void)?
    private var stdout = Data()
    private var stderr = Data()
    private var exitStatus: Int?
    private var rejected = false

    init(
        command: String,
        problem: TunnelProblem,
        complete: @escaping (Result<SSHTunnelExecResult, Error>) -> Void
    ) {
        self.command = command
        self.problem = problem
        self.complete = complete
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { _ in }
    }

    func channelActive(context: ChannelHandlerContext) {
        let request = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(request, promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = message.data else { return }
        let bytes = buffer.readableBytesView
        switch message.type {
        case .channel:
            if stdout.count < Self.maxStdoutBytes {
                stdout.append(contentsOf: bytes.prefix(Self.maxStdoutBytes - stdout.count))
            }
        case .stdErr:
            if stderr.count < Self.maxStderrBytes {
                stderr.append(contentsOf: bytes.prefix(Self.maxStderrBytes - stderr.count))
            }
        default:
            break
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let status as SSHChannelRequestEvent.ExitStatus:
            exitStatus = status.exitStatus
        case is ChannelSuccessEvent:
            break
        case is ChannelFailureEvent:
            rejected = true
            context.close(promise: nil)
        case let channelEvent as ChannelEvent where channelEvent == .inputClosed:
            break
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish()
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        finish()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if let done = complete {
            complete = nil
            done(.failure(SSHTunnelError.connectionFailed(SSHTunnelDiscovery.scrub("\(error)"))))
        }
        context.close(promise: nil)
    }

    private func finish() {
        guard let done = complete else { return }
        complete = nil
        if rejected {
            done(.failure(SSHTunnelError.connectionFailed("The SSH server refused to run the command.")))
            return
        }
        if exitStatus == nil, stdout.isEmpty {
            let message = problem.value ?? "SSH session closed before the command finished."
            done(.failure(SSHTunnelError.connectionFailed(SSHTunnelDiscovery.scrub(message))))
            return
        }
        let result = SSHTunnelExecResult(
            exitCode: exitStatus ?? 0,
            stdout: String(decoding: stdout, as: UTF8.self),
            stderr: String(decoding: stderr, as: UTF8.self)
        )
        done(.success(result))
    }
}

/// Converts between `SSHChannelData` and raw `ByteBuffer` for `direct-tcpip` channels.
private final class SSHDataWrapperHandler: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .channel = message.type, case .byteBuffer(let buffer) = message.data else {
            return
        }
        context.fireChannelRead(wrapInboundOut(buffer))
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let buffer = unwrapOutboundIn(data)
        let wrapped = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
        context.write(wrapOutboundOut(wrapped), promise: promise)
    }
}

/// Bidirectional backpressure-aware glue between a local loopback socket and
/// an SSH `direct-tcpip` child channel running on the same `EventLoop`.
private final class TunnelGlueHandler: ChannelDuplexHandler {
    typealias InboundIn = NIOAny
    typealias OutboundIn = NIOAny
    typealias OutboundOut = NIOAny

    private var partner: TunnelGlueHandler?
    private var context: ChannelHandlerContext?
    private var pendingRead = false

    private init() {}

    static func matchedPair() -> (TunnelGlueHandler, TunnelGlueHandler) {
        let first = TunnelGlueHandler()
        let second = TunnelGlueHandler()
        first.partner = second
        second.partner = first
        return (first, second)
    }

    private func partnerWrite(_ data: NIOAny) {
        context?.write(data, promise: nil)
    }

    private func partnerFlush() {
        context?.flush()
    }

    private func partnerWriteEOF() {
        context?.close(mode: .output, promise: nil)
    }

    private func partnerCloseFull() {
        context?.close(promise: nil)
    }

    private func partnerBecameWritable() {
        if pendingRead {
            pendingRead = false
            context?.read()
        }
    }

    private var partnerWritable: Bool {
        context?.channel.isWritable ?? false
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { _ in }
        if context.channel.isWritable {
            partner?.partnerBecameWritable()
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        partner = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        partner?.partnerWrite(data)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        partner?.partnerFlush()
    }

    func channelInactive(context: ChannelHandlerContext) {
        partner?.partnerCloseFull()
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, case .inputClosed = channelEvent {
            partner?.partnerWriteEOF()
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        partner?.partnerCloseFull()
        context.close(promise: nil)
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable {
            partner?.partnerBecameWritable()
        }
    }

    func read(context: ChannelHandlerContext) {
        if let partner, partner.partnerWritable {
            context.read()
        } else {
            pendingRead = true
        }
    }
}
#endif
