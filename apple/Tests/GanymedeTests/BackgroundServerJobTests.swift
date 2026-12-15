#if os(macOS)
import Foundation
import XCTest

/// The background server's launchd job and the rule that says its process
/// predates the installed app (#1424).
final class BackgroundServerJobTests: XCTestCase {
    // MARK: launchctl print

    private let printed = """
    gui/501/com.ganymede-server.Ganymede.server = {
    \tactive count = 1
    \tpath = /Users/me/Library/LaunchAgents/com.ganymede-server.Ganymede.server.plist
    \ttype = LaunchAgent
    \tstate = running

    \tprogram = /Applications/Ganymede.app/Contents/Helpers/ganymede
    \targuments = {
    \t\t/Applications/Ganymede.app/Contents/Helpers/ganymede
    \t\tserve
    \t}

    \tproperties = keepalive | runatload
    \tpid = 123
    \timmediate reason = inefficient
    \tendpoints = {
    \t\t"com.ganymede-server.Ganymede.server" = {
    \t\t\tpid = 999
    \t\t}
    \t}
    }
    """

    func testTheJobsOwnPIDIsTheFirstPIDLine() {
        XCTAssertEqual(LaunchctlPrint.pid(from: printed), 123)
    }

    func testNestedPIDKeysAfterTheJobsOwnDoNotWin() {
        XCTAssertEqual(LaunchctlPrint.pid(from: "\tpid = 77\n\t\t\tpid = 5\n"), 77)
    }

    func testALoadedJobThatIsNotRunningHasNoPID() {
        let output = """
        gui/501/com.ganymede-server.Ganymede.server = {
        \tstate = waiting
        \tlast exit code = 0
        }
        """
        XCTAssertNil(LaunchctlPrint.pid(from: output))
    }

    func testAMissingJobHasNoPID() {
        XCTAssertNil(LaunchctlPrint.pid(
            from: "Could not find service \"com.ganymede-server.Ganymede.server\" in domain for user gui: 501\n"))
        XCTAssertNil(LaunchctlPrint.pid(from: ""))
    }

    func testPIDZeroAndNonNumbersAreIgnored() {
        XCTAssertNil(LaunchctlPrint.pid(from: "\tpid = 0\n"))
        XCTAssertNil(LaunchctlPrint.pid(from: "\tpid = \n\tpid = abc\n"))
        XCTAssertNil(LaunchctlPrint.pid(from: "\tpid = 99999999999\n"))
        XCTAssertEqual(LaunchctlPrint.pid(from: "\tpid = -4\n\tpid = 8\n"), 8)
        // Other keys that end in "pid" are not the job's pid.
        XCTAssertNil(LaunchctlPrint.pid(from: "\tspawn pid = 8\n\tparent pid = 9\n"))
    }

    // MARK: Staleness

    private let started = Date(timeIntervalSince1970: 1_000_000)

    private func candidate(
        pid: Int32 = 100, version: String = "0.20.0"
    ) -> BackgroundServerStaleCandidate {
        BackgroundServerStaleCandidate(
            pid: pid, url: URL(string: "http://127.0.0.1:62026/")!, token: "tok",
            root: URL(fileURLWithPath: "/Users/me", isDirectory: true), version: version)
    }

    private func evaluate(
        jobPID: Int32? = 100,
        candidates: [BackgroundServerStaleCandidate]? = nil,
        bundled: String? = "0.21.0",
        start: Date? = nil,
        helper: Date? = nil
    ) -> StaleBackgroundServer? {
        BackgroundServerStaleness.evaluate(
            jobPID: jobPID, candidates: candidates ?? [candidate()], bundledVersion: bundled,
            startDate: start, helperCreated: helper)
    }

    func testNoJobPIDIsNeverStale() {
        XCTAssertNil(evaluate(jobPID: nil))
    }

    func testAJobPIDWithoutACandidateIsNeverStale() {
        XCTAssertNil(evaluate(jobPID: 200))
        XCTAssertNil(evaluate(candidates: []))
        // Another server of the old version is not the job's.
        XCTAssertNil(evaluate(candidates: [candidate(pid: 101)]))
    }

    func testAnotherVersionThanTheBundledToolsIsStale() {
        let stale = evaluate()
        XCTAssertEqual(stale?.reason, .versionChanged)
        XCTAssertEqual(stale?.pid, 100)
        XCTAssertEqual(stale?.runningVersion, "0.20.0")
        XCTAssertEqual(stale?.bundledVersion, "0.21.0")
        XCTAssertEqual(stale?.token, "tok")
        XCTAssertEqual(stale?.restartTitle, "Restart to Update (v0.20.0 → v0.21.0)")
    }

    func testTheVersionsAreComparedTrimmed() {
        XCTAssertNil(evaluate(bundled: " 0.20.0\n"))
    }

    func testTheSameVersionIsStaleWhenTheHelperIsNewerThanTheProcess() {
        let stale = evaluate(
            bundled: "0.20.0", start: started, helper: started.addingTimeInterval(60))
        XCTAssertEqual(stale?.reason, .helperReplaced)
        XCTAssertEqual(stale?.runningVersion, "0.20.0")
        XCTAssertEqual(stale?.restartTitle, "Restart to Update")
    }

    func testTheSameVersionIsCurrentWhenTheHelperIsOlderThanTheProcess() {
        XCTAssertNil(evaluate(
            bundled: "0.20.0", start: started, helper: started.addingTimeInterval(-60)))
        // Within the one second of slack, either way.
        XCTAssertNil(evaluate(
            bundled: "0.20.0", start: started, helper: started.addingTimeInterval(0.5)))
        XCTAssertNil(evaluate(
            bundled: "0.20.0", start: started, helper: started.addingTimeInterval(1)))
        XCTAssertNotNil(evaluate(
            bundled: "0.20.0", start: started, helper: started.addingTimeInterval(1.5)))
    }

    func testUnknownDatesNeverMakeAServerStale() {
        XCTAssertNil(evaluate(bundled: "0.20.0", start: nil, helper: started))
        XCTAssertNil(evaluate(bundled: "0.20.0", start: started, helper: nil))
        XCTAssertNil(evaluate(bundled: "0.20.0", start: nil, helper: nil))
    }

    func testAnUnknownBundledVersionNeverMakesAServerStaleByItself() {
        XCTAssertNil(evaluate(bundled: nil))
        XCTAssertNil(evaluate(bundled: "", start: started, helper: started.addingTimeInterval(-60)))
        // The dates still count.
        let stale = evaluate(bundled: nil, start: started, helper: started.addingTimeInterval(60))
        XCTAssertEqual(stale?.reason, .helperReplaced)
        XCTAssertNil(stale?.bundledVersion)
    }

    func testAVersionChangeWinsOverANewerHelper() {
        let stale = evaluate(start: started, helper: started.addingTimeInterval(60))
        XCTAssertEqual(stale?.reason, .versionChanged)
    }

    private struct FakeJob: BackgroundServerJobProbe {
        var pid: Int32?
        var start: Date?
        var helper: Date?
        func jobPID() -> Int32? { pid }
        func startDate(of pid: Int32) -> Date? { start }
        func helperCreationDate() -> Date? { helper }
    }

    func testTheProbeOverloadReadsTheDatesOfTheJobsProcess() {
        let job = FakeJob(pid: 100, start: started, helper: started.addingTimeInterval(60))
        XCTAssertEqual(
            BackgroundServerStaleness.evaluate(
                jobPID: job.jobPID(), candidates: [candidate()], bundledVersion: "0.20.0", probe: job
            )?.reason,
            .helperReplaced)
        XCTAssertNil(BackgroundServerStaleness.evaluate(
            jobPID: nil, candidates: [candidate()], bundledVersion: "0.20.0", probe: job))
    }
}
#endif
