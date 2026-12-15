#if os(macOS)
import Darwin
import Foundation

/// Reads `launchctl print gui/<uid>/<label>` (#1424).
enum LaunchctlPrint {
    /// The pid of the job's own process: the first line whose trimmed text is
    /// `pid = <digits>`. The job's own line comes before any nested
    /// dictionary's. Nil when there is no such line (the job is loaded but not
    /// running, or launchctl said `Could not find service`), or when it names
    /// pid 0.
    static func pid(from output: String) -> Int32? {
        let prefix = "pid = "
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(prefix) else { continue }
            let value = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, value.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { continue }
            guard let pid = Int32(value), pid > 0 else { return nil }
            return pid
        }
        return nil
    }
}

/// What the background server's launchd job and its binary say about whether
/// the running process predates the installed app (#1424), behind a protocol
/// so tests answer without launchd or processes.
protocol BackgroundServerJobProbe: Sendable {
    /// The pid launchd runs the background server job as, or nil when the job
    /// is not loaded or not running. Blocks (runs `launchctl`): call it off
    /// the main thread.
    func jobPID() -> Int32?
    /// When `pid` started, or nil when it can't be read.
    func startDate(of pid: Int32) -> Date?
    /// When the app's bundled `ganymede` file was created, or nil when the
    /// app bundles none.
    func helperCreationDate() -> Date?
}

/// The system's answers: `launchctl print`, `proc_pidinfo` and `stat`.
struct SystemBackgroundServerJobProbe: BackgroundServerJobProbe {
    /// The app's `Contents/Helpers/ganymede`.
    var bundledTool: URL? = SystemThisMacProbe.enclosingAppBundledTool()
    /// How long `launchctl print` may run.
    var timeout: TimeInterval = 2

    func jobPID() -> Int32? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "gui/\(getuid())/\(BackgroundServer.label)"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return LaunchctlPrint.pid(from: text)
    }

    /// `pbi_start_tvsec` and `pbi_start_tvusec` from `proc_pidinfo`, as
    /// `SystemThisMacProbe.parentPID` reads `pbi_ppid`.
    func startDate(of pid: Int32) -> Date? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let got = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard got == size else { return nil }
        let seconds = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        return Date(timeIntervalSince1970: seconds)
    }

    /// The birth time of the canonical bundled helper, resolved as
    /// `SystemThisMacProbe.helperPath` resolves it.
    func helperCreationDate() -> Date? {
        guard let path = SystemThisMacProbe(bundledTool: bundledTool).helperPath else { return nil }
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let birth = st.st_birthtimespec
        return Date(timeIntervalSince1970: Double(birth.tv_sec) + Double(birth.tv_nsec) / 1_000_000_000)
    }
}

/// A live loopback server that could be the background server job's process
/// (#1424).
struct BackgroundServerStaleCandidate: Equatable, Sendable {
    var pid: Int32
    var url: URL
    var token: String
    var root: URL
    var version: String
}

/// The background server's process when it predates the installed app
/// (#1424).
struct StaleBackgroundServer: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        /// The server's version differs from the bundled tool's.
        case versionChanged
        /// Same version, but the bundled tool was replaced after the server
        /// started (a rebuild).
        case helperReplaced
    }

    var pid: Int32
    var url: URL
    var token: String
    var root: URL
    var runningVersion: String
    var bundledVersion: String?
    var reason: Reason

    /// The menu bar's restart item: `Restart to Update (v0.20.0 → v0.21.0)`,
    /// or `Restart to Update` when the versions don't tell the person
    /// anything.
    var restartTitle: String {
        if reason == .versionChanged, let bundledVersion, !bundledVersion.isEmpty {
            return "Restart to Update (v\(runningVersion) → v\(bundledVersion))"
        }
        return "Restart to Update"
    }
}

/// Whether the background server job's process is stale (#1424): launchd,
/// not the process's path or signature, names the job's process, since after
/// an app update the old process fails those checks.
enum BackgroundServerStaleness {
    /// The slack allowed between the helper's creation and the process's
    /// start, for clocks and file-system rounding.
    static let slack: TimeInterval = 1

    /// Nil when `jobPID` is nil or no candidate has that pid. Else
    /// `.versionChanged` when `bundledVersion` is known and differs from the
    /// candidate's, else `.helperReplaced` when both dates are known and the
    /// process started more than `slack` before the helper was created, else
    /// nil. An unknown date or bundled version never makes a server stale.
    static func evaluate(
        jobPID: Int32?,
        candidates: [BackgroundServerStaleCandidate],
        bundledVersion: String?,
        startDate: Date?,
        helperCreated: Date?
    ) -> StaleBackgroundServer? {
        guard let jobPID, let candidate = candidates.first(where: { $0.pid == jobPID }) else {
            return nil
        }
        let running = candidate.version.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundled = bundledVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason: StaleBackgroundServer.Reason
        if let bundled, !bundled.isEmpty, bundled != running {
            reason = .versionChanged
        } else if let startDate, let helperCreated,
                  startDate < helperCreated.addingTimeInterval(-slack)
        {
            reason = .helperReplaced
        } else {
            return nil
        }
        return StaleBackgroundServer(
            pid: candidate.pid, url: candidate.url, token: candidate.token, root: candidate.root,
            runningVersion: running,
            bundledVersion: (bundled?.isEmpty == false) ? bundled : nil,
            reason: reason)
    }

    /// `evaluate` with the dates read from `probe`, only when `jobPID` is one
    /// of the candidates.
    static func evaluate(
        jobPID: Int32?,
        candidates: [BackgroundServerStaleCandidate],
        bundledVersion: String?,
        probe: any BackgroundServerJobProbe
    ) -> StaleBackgroundServer? {
        guard let jobPID, candidates.contains(where: { $0.pid == jobPID }) else { return nil }
        return evaluate(
            jobPID: jobPID,
            candidates: candidates,
            bundledVersion: bundledVersion,
            startDate: probe.startDate(of: jobPID),
            helperCreated: probe.helperCreationDate())
    }
}

/// What the app does with a stale background server (#1424).
enum StaleServerAction: Equatable, Sendable {
    /// Restart it now: no kernel runs on it.
    case restart
    /// Ask first: kernels run on it, or the kernel list couldn't be read.
    case ask

    /// `kernelCount` is nil when the kernels couldn't be listed.
    static func decide(kernelCount: Int?) -> StaleServerAction {
        kernelCount == 0 ? .restart : .ask
    }
}
#endif
