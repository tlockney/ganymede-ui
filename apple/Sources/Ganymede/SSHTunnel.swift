import Foundation
import Observation

/// Configuration for connecting to a remote machine's Ganymede server over an
/// SSH tunnel (#707). Equality drives reconnect decisions when a remote is
/// edited (non-transport fields like display name do not restart a live tunnel).
struct SSHTunnelConfig: Equatable, Hashable, Sendable {
    var remoteID: UUID
    var host: String
    var user: String
    var port: Int?
    var autoStartServer: Bool
    var startFolder: String?

    init(
        remoteID: UUID,
        host: String,
        user: String = "",
        port: Int? = nil,
        autoStartServer: Bool = false,
        startFolder: String? = nil
    ) {
        self.remoteID = remoteID
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.user = user.trimmingCharacters(in: .whitespaces)
        self.port = port
        self.autoStartServer = autoStartServer
        self.startFolder = startFolder.flatMap(Remote.startFolderSetting)
    }

    init?(remote: Remote) {
        guard remote.usesSSHTunnel,
              let ssh = remote.ssh,
              ssh.isValid,
              let tunnel = remote.sshTunnel
        else { return nil }
        self.init(
            remoteID: remote.id,
            host: ssh.host,
            user: ssh.user,
            port: ssh.port,
            autoStartServer: tunnel.autoStartServer,
            startFolder: remote.resolvedStartFolder
        )
    }

    var isValid: Bool {
        Remote.SSH(host: host, user: user, port: port).isValid
            && Remote.isValidStartFolder(startFolder ?? "")
    }
}

/// A live local `127.0.0.1` port forward to a remote machine's loopback
/// `ganymede serve`, kept strictly in memory (#707). Never logs or formats
/// `token` in string descriptions.
struct SSHTunnelEndpoint: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Local loopback listener port on `127.0.0.1`.
    var localPort: Int
    /// Validated loopback host on the remote (`"127.0.0.1"` or `"::1"`).
    var remoteHost: String
    /// Loopback port of `ganymede serve` on the remote.
    var remotePort: Int
    /// Validated base path on the remote server (`"/"` or `"/prefix/"`).
    var basePath: String
    /// Auth token read over SSH; kept in memory only and passed to `ServerHost.addMachine`.
    var token: String
    /// Remote server's `root_dir`, if reported.
    var rootDir: String?

    /// The loopback URL mounted under `/machines/{id}/`. Always `127.0.0.1`.
    var localURL: String {
        if basePath == "/" || basePath.isEmpty {
            return "http://127.0.0.1:\(localPort)"
        }
        let trimmed = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
        return "http://127.0.0.1:\(localPort)\(trimmed)"
    }

    var description: String {
        "SSHTunnelEndpoint(127.0.0.1:\(localPort) -> \(remoteHost):\(remotePort), basePath: \(basePath), token: <redacted>)"
    }

    var debugDescription: String { description }
}

/// A running remote loopback Ganymede/Jupyter server discovered over SSH (#707).
/// Never exposes `token` in `description` or `debugDescription`.
struct SSHTunnelDiscoveredServer: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Loopback host on the remote (`"127.0.0.1"` or `"::1"`).
    var remoteHost: String
    /// Loopback port on the remote (`1...65535`).
    var remotePort: Int
    /// Normalized base URL path starting with `"/"`.
    var basePath: String
    /// Auth token discovered over SSH (empty string when server has auth disabled).
    var token: String
    /// Remote `root_dir`, when reported.
    var rootDir: String?
    /// Remote server PID, when reported.
    var pid: Int?
    /// Remote `ganymede_version`, when reported.
    var ganymedeVersion: String?
    /// Remote `hostname` field from `jpserver-<pid>.json`, when reported.
    var hostname: String?

    var description: String {
        "SSHTunnelDiscoveredServer(\(remoteHost):\(remotePort)\(basePath), pid: \(pid.map(String.init) ?? "nil"), token: <redacted>)"
    }

    var debugDescription: String { description }
}

/// Result of running a fixed command over an SSH session.
struct SSHTunnelExecResult: Equatable, Sendable {
    var exitCode: Int
    var stdout: String
    var stderr: String
}

/// Live status of one SSH tunnel, shown in Settings › Remotes. Never holds tokens.
enum SSHTunnelStatus: Equatable, Sendable {
    case idle
    case connecting
    case startingServer
    case connected(localPort: Int)
    case reconnecting(attempt: Int, error: String?)
    case paused

    var summary: String {
        switch self {
        case .idle:
            return "Tunnel idle"
        case .connecting:
            return "Connecting over SSH…"
        case .startingServer:
            return "Starting ganymede serve…"
        case .connected:
            return "Tunnel connected"
        case .reconnecting(let attempt, let error):
            if let error, !error.isEmpty {
                return "Reconnecting (attempt \(attempt)): \(error)"
            }
            return "Reconnecting (attempt \(attempt))…"
        case .paused:
            return "Tunnel paused while in background"
        }
    }
}

/// Errors produced during SSH tunnel setup, discovery, or forwarding.
/// All messages are guaranteed free of server tokens.
enum SSHTunnelError: LocalizedError, Equatable, Sendable {
    case invalidConfig(String)
    case ganymedeNotFound
    case noRunningServer
    case serverStartFailed(String)
    case serverStartTimedOut
    case invalidDiscoveryOutput(String)
    case nonLoopbackServer(String)
    case missingSSHKey
    case connectionFailed(String)
    case forwardingFailed(String)
    case disconnected(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfig(let detail):
            return "Invalid SSH tunnel configuration: \(detail)"
        case .ganymedeNotFound:
            return "ganymede was not found on the remote host. Install ganymede there or add it to PATH."
        case .noRunningServer:
            return "No running ganymede serve was found on the remote host."
        case .serverStartFailed(let detail):
            return detail.isEmpty
                ? "Could not start ganymede serve on the remote host."
                : "Could not start ganymede serve on the remote host: \(detail)"
        case .serverStartTimedOut:
            return "Started ganymede serve on the remote host, but it did not become ready in time."
        case .invalidDiscoveryOutput(let detail):
            return "Could not read remote server info: \(detail)"
        case .nonLoopbackServer(let host):
            return "Refused remote server on non-loopback address “\(host)”; SSH tunnels only forward to loopback."
        case .missingSSHKey:
            return "No SSH key is configured. Generate or import one in Settings › Remotes."
        case .connectionFailed(let detail):
            return detail.isEmpty ? "Could not connect over SSH." : detail
        case .forwardingFailed(let detail):
            return detail.isEmpty ? "Could not open local SSH port forward." : detail
        case .disconnected(let detail):
            return detail.isEmpty ? "SSH tunnel disconnected." : detail
        }
    }
}

/// Fixed, shell-injection-safe commands executed on the remote over SSH (#707).
enum SSHTunnelCommands {
    /// Separator printed between `ganymede info --json` and each live
    /// `jpserver-<pid>.json` payload. Plain ASCII on its own line cannot appear
    /// inside valid JSON strings (which escape newlines).
    static let serverSeparator = "---GANYMEDE-SERVER-INFO---"

    /// Standard user install locations prepended to PATH for non-interactive SSH
    /// sessions (which often omit `~/.local/bin` and Homebrew paths).
    private static let pathExport =
        #"PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$HOME/.cargo/bin:/Applications/Ganymede.app/Contents/Helpers:$PATH"; export PATH"#

    /// Fixed read-only discovery command with zero dynamic interpolation and no
    /// embedded single quotes (safe across sh, bash, zsh, dash, csh, tcsh, and fish).
    ///
    /// Runs `ganymede info --json`, then reads every live `jpserver-*.json` file
    /// in `runtime_dir` (checking `kill -0 "$pid"` so stale files are skipped).
    static let discoverCommand: String = {
        let body = [
            pathExport,
            #"command -v ganymede >/dev/null 2>&1 || exit 127"#,
            #"info=$(ganymede info --json) || exit $?"#,
            #"printf "%s\n" "$info""#,
            #"rdir=$(ganymede info | sed -n "s/^runtime dir[[:space:]]*//p" | head -n 1)"#,
            #"if [ -n "$rdir" ] && [ -d "$rdir" ]; then"#,
            #"  for f in "$rdir"/jpserver-*.json; do"#,
            #"    [ -f "$f" ] || continue"#,
            #"    base=${f##*/}"#,
            #"    pid=${base#jpserver-}"#,
            #"    pid=${pid%.json}"#,
            #"    case "$pid" in ""|*[!0-9]*) continue ;; esac"#,
            #"    kill -0 "$pid" 2>/dev/null || continue"#,
            #"    printf "\n\#(serverSeparator)\n""#,
            #"    cat "$f""#,
            #"    printf "\n""#,
            #"  done"#,
            #"fi"#,
        ].joined(separator: "; ")
        return "sh -c '\(body)'"
    }()

    /// Fixed detached `ganymede serve` starter. When `startFolder` is provided,
    /// it is strictly validated and passed as positional argument `$1` (never
    /// interpolated into the script body and never `eval`ed).
    static func startServerCommand(startFolder: String?) throws -> String {
        let body = [
            pathExport,
            #"command -v ganymede >/dev/null 2>&1 || exit 127"#,
            #"extra="""#,
            #"if ganymede serve --help 2>&1 | grep -q -- --path-from-login-shell; then extra="--path-from-login-shell"; fi"#,
            #"if [ -n "$1" ] && [ -d "$HOME/$1" ]; then"#,
            #"  nohup ganymede serve --ip 127.0.0.1 --port 0 $extra --root-dir "$HOME/$1" </dev/null >/dev/null 2>&1 &"#,
            #"else"#,
            #"  nohup ganymede serve --ip 127.0.0.1 --port 0 $extra </dev/null >/dev/null 2>&1 &"#,
            #"fi"#,
        ].joined(separator: "; ")
        let raw = startFolder?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty {
            return "sh -c '\(body)'"
        }
        guard Remote.isValidStartFolder(raw),
              let clean = Remote.startFolderSetting(raw),
              !containsControlCharacters(clean)
        else {
            throw SSHTunnelError.invalidConfig("Invalid start folder for remote auto-start.")
        }
        let escaped = try shellEscapeSingleQuoted(clean)
        return "sh -c '\(body)' _ \(escaped)"
    }

    /// Quotes `value` as a single literal argument safe in sh, bash, zsh, dash,
    /// csh, tcsh, and fish. Rejects control characters and backslashes.
    static func shellEscapeSingleQuoted(_ value: String) throws -> String {
        guard !containsControlCharacters(value), !value.contains("\\") else {
            throw SSHTunnelError.invalidConfig("Value contains unsafe characters.")
        }
        let escaped = value.replacingOccurrences(of: "'", with: #"'"'"'"#)
        return "'\(escaped)'"
    }

    private static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }
}

/// Strictly parses `ganymede info --json` and `jpserver-*.json` payloads
/// returned over SSH, enforcing loopback-only targets and scrubbing secrets (#707).
enum SSHTunnelDiscovery {
    /// Marker written by the Mac app's embedded server info file (`AppMCP.appMarker`, #934),
    /// skipped on all platforms because it does not expose the embedded server's full token.
    static let embeddedAppMarker = "ganymede_app"

    /// Parses stdout from `SSHTunnelCommands.discoverCommand` (or a standalone
    /// `ganymede info --json` object that embeds server details directly).
    ///
    /// Returns `nil` when `ganymede info --json` parsed cleanly and no running
    /// server was reported. Throws on malformed JSON or when only non-loopback
    /// servers were advertised.
    static func parseDiscoveryOutput(_ output: String) throws -> SSHTunnelDiscoveredServer? {
        let normalized = output.replacingOccurrences(of: "\r\n", with: "\n")
        let segments = splitSegments(normalized)
        guard let firstSegment = segments.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !firstSegment.isEmpty
        else {
            throw SSHTunnelError.invalidDiscoveryOutput("empty output from ganymede info")
        }
        guard let infoData = firstSegment.data(using: .utf8),
              let infoObject = try? JSONSerialization.jsonObject(with: infoData) as? [String: Any]
        else {
            throw SSHTunnelError.invalidDiscoveryOutput("ganymede info did not return a JSON object")
        }

        var validCandidates: [SSHTunnelDiscoveredServer] = []
        var rejectedNonLoopbackHost: String?

        func consider(_ dict: [String: Any]) {
            if dict[embeddedAppMarker] as? Bool == true { return }
            switch parseServerObject(dict) {
            case .valid(let server):
                validCandidates.append(server)
            case .nonLoopback(let host):
                if rejectedNonLoopbackHost == nil { rejectedNonLoopbackHost = host }
            case .notAServer, .invalid:
                break
            }
        }

        // 1. Direct server info inside `ganymede info --json` (top-level or `server`/`servers`).
        if infoObject["url"] is String {
            consider(infoObject)
        }
        if let server = infoObject["server"] as? [String: Any] {
            consider(server)
        }
        if let servers = infoObject["servers"] as? [[String: Any]] {
            for entry in servers {
                consider(entry)
            }
        }

        // 2. Live `jpserver-<pid>.json` payloads appended after `serverSeparator`.
        for segment in segments.dropFirst() {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            consider(object)
        }

        if let best = selectBestCandidate(from: validCandidates) {
            return best
        }
        if let host = rejectedNonLoopbackHost {
            throw SSHTunnelError.nonLoopbackServer(host)
        }
        return nil
    }

    /// Normalizes a loopback host (`127.0.0.1`, `localhost`, `::1`, `[::1]`)
    /// to the literal address to dial on the remote (`"127.0.0.1"` or `"::1"`).
    /// Returns `nil` for wildcard (`0.0.0.0`, `::`) or any non-loopback host.
    static func normalizeLoopbackHost(_ rawHost: String) -> String? {
        let lowered = ThisMacServer.normalize(rawHost.trimmingCharacters(in: .whitespaces))
        switch lowered {
        case "127.0.0.1", "localhost", "localhost.":
            return "127.0.0.1"
        case "::1":
            return "::1"
        default:
            return nil
        }
    }

    /// Validates and normalizes `base_url` (or URL path): must start with `"/"`,
    /// contain no query/fragment/backslash/control/whitespace characters, and
    /// contain no `.` or `..` segments.
    static func validateBasePath(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return "/" }
        guard raw.hasPrefix("/") else { return nil }
        guard !raw.contains("?"), !raw.contains("#"), !raw.contains("\\") else { return nil }
        guard raw.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }) else { return nil }
        let segments = raw.split(separator: "/", omittingEmptySubsequences: true)
        guard !segments.contains(where: { FolderEntry.isDotSegment(String($0)) }) else { return nil }
        if segments.isEmpty { return "/" }
        return "/" + segments.joined(separator: "/") + "/"
    }

    /// Scrubs any known secret tokens and URL/header token patterns from
    /// diagnostic strings so remote tokens can never leak to logs or UI alerts.
    static func scrub(_ text: String, tokens: [String] = []) -> String {
        var result = text
        for token in tokens where !token.isEmpty {
            result = result.replacingOccurrences(of: token, with: "<redacted>")
        }
        let patterns: [(String, String)] = [
            (#"(?i)([?&]token=)[^&\s'"`)]+"#, "$1<redacted>"),
            (#"(?i)(authorization:\s*token\s+)[^\s'"`)]+"#, "$1<redacted>"),
            (#"(?i)("token"\s*:\s*")[^"]+(")"#, "$1<redacted>$2"),
        ]
        for (pattern, replacement) in patterns {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 240 {
            return String(trimmed.prefix(240)) + "…"
        }
        return trimmed
    }

    private enum CandidateOutcome {
        case valid(SSHTunnelDiscoveredServer)
        case nonLoopback(String)
        case notAServer
        case invalid
    }

    private static func parseServerObject(_ dict: [String: Any]) -> CandidateOutcome {
        guard let urlString = dict["url"] as? String, !urlString.isEmpty else {
            return .notAServer
        }
        if dict["secure"] as? Bool == true {
            return .invalid
        }
        guard let components = URLComponents(string: urlString),
              components.scheme?.lowercased() == "http",
              let rawHost = components.host, !rawHost.isEmpty
        else {
            return .invalid
        }
        guard let remoteHost = normalizeLoopbackHost(rawHost) else {
            return .nonLoopback(rawHost)
        }
        let port = components.port ?? (dict["port"] as? Int)
        guard let port, (1...65535).contains(port) else {
            return .invalid
        }
        let rawBasePath: String? = (dict["base_url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (components.path.isEmpty ? nil : components.path)
        guard let basePath = validateBasePath(rawBasePath) else {
            return .invalid
        }
        let tokenFromField = dict["token"] as? String
        let tokenFromQuery = components.queryItems?.first(where: { $0.name == "token" })?.value
        let token = (tokenFromField?.isEmpty == false ? tokenFromField : nil)
            ?? (tokenFromQuery?.isEmpty == false ? tokenFromQuery : nil)
            ?? ""
        let rootDir = (dict["root_dir"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let pid = dict["pid"] as? Int
        let ganymedeVersion = (dict["ganymede_version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let hostname = (dict["hostname"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return .valid(SSHTunnelDiscoveredServer(
            remoteHost: remoteHost,
            remotePort: port,
            basePath: basePath,
            token: token,
            rootDir: rootDir,
            pid: pid,
            ganymedeVersion: ganymedeVersion,
            hostname: hostname
        ))
    }

    private static func selectBestCandidate(
        from candidates: [SSHTunnelDiscoveredServer]
    ) -> SSHTunnelDiscoveredServer? {
        candidates.max { lhs, rhs in
            candidateSortKey(lhs) < candidateSortKey(rhs)
        }
    }

    private static func candidateSortKey(
        _ server: SSHTunnelDiscoveredServer
    ) -> (Int, Int, Int, Int) {
        let isGanymede = server.ganymedeVersion != nil ? 1 : 0
        let explicitLoopback: Int
        if let hostname = server.hostname {
            explicitLoopback = normalizeLoopbackHost(hostname) != nil ? 1 : 0
        } else {
            explicitLoopback = 1
        }
        let hasToken = server.token.isEmpty ? 0 : 1
        let pid = server.pid ?? 0
        return (isGanymede, explicitLoopback, hasToken, pid)
    }

    private static func splitSegments(_ output: String) -> [String] {
        var segments: [String] = []
        var current: [String] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == SSHTunnelCommands.serverSeparator {
                segments.append(current.joined(separator: "\n"))
                current = []
            } else {
                current.append(String(line))
            }
        }
        segments.append(current.joined(separator: "\n"))
        return segments
    }
}

/// Capped exponential backoff schedule for SSH tunnel reconnects (#707).
enum SSHTunnelBackoff {
    static let firstRetrySeconds = 1.0
    static let maxBackoffSeconds = 30.0
    /// How long a tunnel must stay up before consecutive reconnect failures reset.
    static let stableResetDuration: Duration = .seconds(10)

    /// Wait duration after `failures` consecutive failures: 1s, 2s, 4s, 8s, 16s, 30s, 30s…
    static func delay(afterFailures failures: Int) -> Duration {
        guard failures > 0 else { return .seconds(firstRetrySeconds) }
        let steps = min(failures - 1, 6)
        let seconds = min(maxBackoffSeconds, firstRetrySeconds * Double(1 << steps))
        return .milliseconds(Int64((seconds * 1000).rounded()))
    }
}

/// An open SSH session capable of running discovery/start commands and opening
/// a local `127.0.0.1` port forward on the same SSH connection (#707).
protocol SSHTunnelSession: AnyObject, Sendable {
    /// Runs `command` over this SSH session and returns its exit code and output.
    func exec(_ command: String) async throws -> SSHTunnelExecResult
    /// Binds a local `127.0.0.1` ephemeral port forwarding to `remoteHost:remotePort`
    /// over this same SSH session, returning the bound local port.
    func startForward(remoteHost: String, remotePort: Int) async throws -> Int
    /// Invoked once when the underlying SSH session drops unexpectedly.
    var onDisconnect: (@Sendable (String?) -> Void)? { get set }
    /// Tears down the local listener and SSH session synchronously and idempotently.
    func close()
}

/// Opens SSH sessions for `SSHTunnelManager`; replaced by a fake in unit tests.
protocol SSHTunnelConnector: Sendable {
    func openSession(config: SSHTunnelConfig) async throws -> any SSHTunnelSession
}

/// Monotonic time and cancellable sleep; replaced by a deterministic fake in tests.
protocol SSHTunnelClock: Sendable {
    func now() -> Duration
    func sleep(for duration: Duration) async throws
}

struct SystemSSHTunnelClock: SSHTunnelClock {
    private static let origin = ContinuousClock.now

    func now() -> Duration {
        Self.origin.duration(to: ContinuousClock.now)
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

/// Thread-safe one-shot signal for unexpected tunnel disconnects, preventing
/// lost wakeups if a session drops before `wait()` starts.
private final class DisconnectSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var reason: String?
    private var continuation: CheckedContinuation<String?, Never>?

    func fire(_ reason: String?) {
        let cont: CheckedContinuation<String?, Never>? = lock.withLock {
            guard !fired else { return nil }
            fired = true
            self.reason = reason
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: reason)
    }

    func wait() async -> String? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                let existing: (Bool, String?) = lock.withLock {
                    if fired {
                        return (true, reason)
                    }
                    continuation = cont
                    return (false, nil)
                }
                if existing.0 {
                    cont.resume(returning: existing.1)
                }
            }
        } onCancel: {
            self.fire(nil)
        }
    }
}

/// Manages active SSH tunnels for all remotes configured with `Remote.SSHTunnel`
/// (#707): discovery, optional auto-start, local `127.0.0.1` forwarding,
/// exponential-backoff reconnection, clean teardown before port release, and
/// iOS background pause/resume.
@MainActor
@Observable
final class SSHTunnelManager {
    /// Active local `127.0.0.1` tunnel endpoints by remote ID (strictly in memory).
    private(set) var endpoints: [UUID: SSHTunnelEndpoint] = [:]
    /// Live status per remote ID (never contains tokens).
    private(set) var statuses: [UUID: SSHTunnelStatus] = [:]
    /// Whether tunnels are paused (iOS background lifecycle).
    private(set) var isPaused = false

    /// Called synchronously on the main actor whenever `endpoints` changes.
    /// Always called with the dropped endpoint already cleared BEFORE the old
    /// local listening port is closed, so `ServerHost.removeMachine` runs first.
    @ObservationIgnored var onEndpointsChanged: (() -> Void)?
    /// Called when a tunnel becomes ready and mounted (so reachability rechecks immediately).
    @ObservationIgnored var onTunnelConnected: ((UUID) -> Void)?
    /// Called when a live tunnel drops unexpectedly (so reachability marks offline immediately).
    @ObservationIgnored var onTunnelDropped: ((UUID) -> Void)?

    @ObservationIgnored private let connector: any SSHTunnelConnector
    @ObservationIgnored private let clock: any SSHTunnelClock
    @ObservationIgnored private let autoStartPollInterval: Duration
    @ObservationIgnored private let autoStartTimeout: Duration
    @ObservationIgnored private let stableResetDuration: Duration
    @ObservationIgnored private let unhealthyGraceDuration: Duration

    private final class Worker {
        var config: SSHTunnelConfig
        var generation: Int
        var task: Task<Void, Never>?
        var session: (any SSHTunnelSession)?
        var disconnectSignal: DisconnectSignal?
        var connectedAt: Duration?
        var retryWaiter: CheckedContinuation<Void, Never>?

        init(config: SSHTunnelConfig, generation: Int) {
            self.config = config
            self.generation = generation
        }

        func wakeRetry() {
            let waiter = retryWaiter
            retryWaiter = nil
            waiter?.resume()
        }
    }

    @ObservationIgnored private var workers: [UUID: Worker] = [:]
    @ObservationIgnored private var nextGeneration = 0

    init(
        connector: any SSHTunnelConnector,
        clock: any SSHTunnelClock = SystemSSHTunnelClock(),
        autoStartPollInterval: Duration = .milliseconds(250),
        autoStartTimeout: Duration = .seconds(15),
        stableResetDuration: Duration = SSHTunnelBackoff.stableResetDuration,
        unhealthyGraceDuration: Duration = .seconds(5)
    ) {
        self.connector = connector
        self.clock = clock
        self.autoStartPollInterval = autoStartPollInterval
        self.autoStartTimeout = autoStartTimeout
        self.stableResetDuration = stableResetDuration
        self.unhealthyGraceDuration = unhealthyGraceDuration
    }

    func endpoint(for id: UUID) -> SSHTunnelEndpoint? {
        endpoints[id]
    }

    func status(for id: UUID) -> SSHTunnelStatus {
        statuses[id] ?? .idle
    }

    /// The start folder for a tunneled remote's Files tab: `nil` when the
    /// discovered remote server is already rooted at `remote.resolvedStartFolder`
    /// (for instance after auto-start with `--root-dir`), otherwise the
    /// configured relative `startFolder`.
    func effectiveStartFolder(for remote: Remote) -> String? {
        guard let configured = remote.resolvedStartFolder else { return nil }
        guard remote.usesSSHTunnel,
              let rootDir = endpoints[remote.id]?.rootDir
        else { return configured }
        let normalizedRoot = rootDir.hasSuffix("/") && rootDir.count > 1
            ? String(rootDir.dropLast())
            : rootDir
        if normalizedRoot.hasSuffix("/" + configured) {
            return nil
        }
        return configured
    }

    /// Reconciles active tunnels with `remotes`: starts new tunnels, restarts
    /// tunnels whose SSH/tunnel config changed, tears down removed or disabled
    /// ones, and leaves unchanged live tunnels alone.
    func sync(remotes: [Remote]) {
        var desired: [UUID: SSHTunnelConfig] = [:]
        for remote in remotes {
            if let config = SSHTunnelConfig(remote: remote) {
                desired[remote.id] = config
            }
        }

        // Remove tunnels no longer configured.
        let removedIDs = workers.keys.filter { desired[$0] == nil }
        for id in removedIDs {
            teardownWorker(id, removeEntry: true)
        }

        // Start new tunnels or restart those whose transport config changed.
        for (id, config) in desired {
            if let existing = workers[id] {
                if existing.config == config {
                    if !isPaused && existing.task == nil {
                        startWorkerTask(existing)
                    }
                    continue
                }
                teardownWorker(id, removeEntry: true)
            }
            nextGeneration += 1
            let worker = Worker(config: config, generation: nextGeneration)
            workers[id] = worker
            if isPaused {
                statuses[id] = .paused
            } else {
                startWorkerTask(worker)
            }
        }
    }

    /// Pauses all tunnels (iOS app entered background): unmounts every tunneled
    /// machine first, closes all active SSH sessions and local listeners, and
    /// cancels pending reconnect timers.
    func pauseAll() {
        guard !isPaused else { return }
        isPaused = true
        for id in Array(workers.keys) {
            teardownWorker(id, removeEntry: false)
            statuses[id] = .paused
        }
    }

    /// Resumes all configured tunnels (iOS app became active), resetting backoff.
    func resumeAll() {
        guard isPaused else { return }
        isPaused = false
        for worker in workers.values {
            nextGeneration += 1
            worker.generation = nextGeneration
            startWorkerTask(worker)
        }
    }

    /// Stops and cleans up all tunnels immediately (app quit or server stop).
    func stopAll() {
        isPaused = false
        for id in Array(workers.keys) {
            teardownWorker(id, removeEntry: true)
        }
    }

    /// Called when reachability checks see a mounted tunneled machine stop
    /// answering (e.g. remote `ganymede serve` restarted on a new port while
    /// SSH stayed up). Triggers a reconnect if outside the startup grace window.
    func reportUnhealthy(remoteID: UUID) {
        guard !isPaused,
              let worker = workers[remoteID],
              endpoints[remoteID] != nil,
              let connectedAt = worker.connectedAt
        else { return }
        let elapsed = clock.now() - connectedAt
        guard elapsed >= unhealthyGraceDuration else { return }
        worker.disconnectSignal?.fire("The remote Ganymede server stopped answering.")
    }

    /// Wakes a single tunnel out of backoff sleep so it retries immediately.
    func retryNow(remoteID: UUID) {
        guard !isPaused, let worker = workers[remoteID] else { return }
        worker.wakeRetry()
    }

    /// Wakes all backing-off tunnels (for example after adding an SSH key on iOS).
    func retryWaiting() {
        guard !isPaused else { return }
        for worker in workers.values {
            worker.wakeRetry()
        }
    }

    // MARK: - Private lifecycle

    private func teardownWorker(_ id: UUID, removeEntry: Bool) {
        guard let worker = workers[id] else {
            if removeEntry {
                statuses[id] = nil
                clearEndpoint(id)
            }
            return
        }
        nextGeneration += 1
        worker.generation = nextGeneration
        worker.task?.cancel()
        worker.task = nil
        worker.wakeRetry()
        worker.disconnectSignal?.fire(nil)
        worker.disconnectSignal = nil
        worker.connectedAt = nil
        // CRITICAL: unmount from ServerHost BEFORE closing the local listener
        // so the ephemeral local port can never be reused while still mounted.
        clearEndpoint(id)
        let session = worker.session
        worker.session = nil
        session?.close()
        if removeEntry {
            workers[id] = nil
            statuses[id] = nil
        }
    }

    private func clearEndpoint(_ id: UUID) {
        guard endpoints[id] != nil else { return }
        endpoints[id] = nil
        onEndpointsChanged?()
    }

    private func startWorkerTask(_ worker: Worker) {
        worker.task?.cancel()
        let generation = worker.generation
        let config = worker.config
        worker.task = Task { [weak self] in
            await self?.runLoop(worker: worker, config: config, generation: generation)
        }
    }

    private func isCurrent(_ worker: Worker, generation: Int) -> Bool {
        !Task.isCancelled && !isPaused && workers[worker.config.remoteID] === worker && worker.generation == generation
    }

    private func runLoop(worker: Worker, config: SSHTunnelConfig, generation: Int) async {
        let id = config.remoteID
        var consecutiveFailures = 0

        while isCurrent(worker, generation: generation) {
            statuses[id] = .connecting
            var session: (any SSHTunnelSession)?
            var discoveredToken = ""

            do {
                guard config.isValid else {
                    throw SSHTunnelError.invalidConfig("Invalid SSH host, user, port, or start folder.")
                }

                let opened = try await connector.openSession(config: config)
                session = opened
                guard isCurrent(worker, generation: generation) else {
                    opened.close()
                    return
                }
                worker.session = opened

                let signal = DisconnectSignal()
                worker.disconnectSignal = signal
                opened.onDisconnect = { reason in
                    signal.fire(reason)
                }

                // 1. Discover running server (or optionally start `ganymede serve`).
                let discovered = try await discoverOrStartServer(
                    session: opened,
                    config: config,
                    worker: worker,
                    generation: generation
                )
                discoveredToken = discovered.token
                guard isCurrent(worker, generation: generation) else {
                    opened.close()
                    return
                }

                // 2. Open local 127.0.0.1 port forward over the same SSH session.
                let localPort = try await opened.startForward(
                    remoteHost: discovered.remoteHost,
                    remotePort: discovered.remotePort
                )
                guard (1...65535).contains(localPort) else {
                    throw SSHTunnelError.forwardingFailed("SSH forward returned an invalid local port.")
                }
                guard isCurrent(worker, generation: generation) else {
                    opened.close()
                    return
                }

                // 3. Publish endpoint so AppModel mounts `/machines/{id}/`.
                let endpoint = SSHTunnelEndpoint(
                    localPort: localPort,
                    remoteHost: discovered.remoteHost,
                    remotePort: discovered.remotePort,
                    basePath: discovered.basePath,
                    token: discovered.token,
                    rootDir: discovered.rootDir
                )
                let connectedAt = clock.now()
                worker.connectedAt = connectedAt
                endpoints[id] = endpoint
                statuses[id] = .connected(localPort: localPort)
                onEndpointsChanged?()
                onTunnelConnected?(id)

                // 4. Wait until the tunnel drops, reports unhealthy, or is torn down.
                let dropReason = await signal.wait()
                let elapsed = clock.now() - connectedAt
                worker.connectedAt = nil
                worker.disconnectSignal = nil

                // Unmount BEFORE closing local forward!
                let wasCurrent = isCurrent(worker, generation: generation)
                if wasCurrent {
                    clearEndpoint(id)
                    onTunnelDropped?(id)
                }
                if worker.session === opened {
                    worker.session = nil
                }
                opened.close()
                session = nil

                guard wasCurrent else { return }

                if elapsed >= stableResetDuration {
                    consecutiveFailures = 0
                }
                consecutiveFailures += 1
                let scrubbedReason = dropReason.map {
                    SSHTunnelDiscovery.scrub($0, tokens: [discoveredToken])
                }
                statuses[id] = .reconnecting(attempt: consecutiveFailures, error: scrubbedReason)
                await sleepBackoff(
                    worker: worker,
                    generation: generation,
                    failures: consecutiveFailures
                )
            } catch {
                if let active = session {
                    if isCurrent(worker, generation: generation) {
                        clearEndpoint(id)
                    }
                    if worker.session === active {
                        worker.session = nil
                    }
                    active.close()
                }
                worker.disconnectSignal = nil
                worker.connectedAt = nil

                guard isCurrent(worker, generation: generation) else { return }

                consecutiveFailures += 1
                let message = SSHTunnelDiscovery.scrub(
                    error.localizedDescription,
                    tokens: [discoveredToken]
                )
                statuses[id] = .reconnecting(attempt: consecutiveFailures, error: message)
                await sleepBackoff(
                    worker: worker,
                    generation: generation,
                    failures: consecutiveFailures
                )
            }
        }
    }

    private func discoverOrStartServer(
        session: any SSHTunnelSession,
        config: SSHTunnelConfig,
        worker: Worker,
        generation: Int
    ) async throws -> SSHTunnelDiscoveredServer {
        if let found = try await discoverOnce(session: session) {
            return found
        }
        guard config.autoStartServer else {
            throw SSHTunnelError.noRunningServer
        }
        guard isCurrent(worker, generation: generation) else {
            throw CancellationError()
        }
        statuses[config.remoteID] = .startingServer
        let startCmd = try SSHTunnelCommands.startServerCommand(startFolder: config.startFolder)
        let startResult = try await session.exec(startCmd)
        if startResult.exitCode == 127 {
            throw SSHTunnelError.ganymedeNotFound
        }
        if startResult.exitCode != 0 {
            let detail = SSHTunnelDiscovery.scrub(startResult.stderr)
            throw SSHTunnelError.serverStartFailed(detail)
        }

        let deadline = clock.now() + autoStartTimeout
        while isCurrent(worker, generation: generation) {
            if let found = try await discoverOnce(session: session) {
                return found
            }
            let remaining = deadline - clock.now()
            if remaining <= .zero {
                throw SSHTunnelError.serverStartTimedOut
            }
            let wait = remaining < autoStartPollInterval ? remaining : autoStartPollInterval
            try await clock.sleep(for: wait)
        }
        throw CancellationError()
    }

    private func discoverOnce(
        session: any SSHTunnelSession
    ) async throws -> SSHTunnelDiscoveredServer? {
        let result = try await session.exec(SSHTunnelCommands.discoverCommand)
        if result.exitCode == 127 {
            throw SSHTunnelError.ganymedeNotFound
        }
        if result.exitCode != 0 {
            let detail = SSHTunnelDiscovery.scrub(result.stderr)
            throw SSHTunnelError.connectionFailed(
                detail.isEmpty ? "ganymede info exited with status \(result.exitCode)." : detail
            )
        }
        return try SSHTunnelDiscovery.parseDiscoveryOutput(result.stdout)
    }

    /// Sleeps for the exponential backoff delay, waking early on `retryNow` or cancellation.
    private func sleepBackoff(worker: Worker, generation: Int, failures: Int) async {
        let delay = SSHTunnelBackoff.delay(afterFailures: failures)
        var sleeper: Task<Void, Never>?
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                guard self.isCurrent(worker, generation: generation) else {
                    cont.resume()
                    return
                }
                worker.retryWaiter = cont
                sleeper = Task { [clock] in
                    try? await clock.sleep(for: delay)
                    await MainActor.run {
                        worker.wakeRetry()
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in
                worker.wakeRetry()
            }
        }
        sleeper?.cancel()
    }
}
