import XCTest
import Foundation
@testable import MoraxCockpitKit

/// Records every action instead of touching the machine. The boost must never run
/// against real processes in tests: it kills Claude CLI sessions older than 10 hours.
private final class FakeVibeProcessControl: VibeProcessControlling, @unchecked Sendable {
    private let lock = NSLock()
    private let processes: [VibeProcessEntry]
    private let hasSimulator: Bool
    private var _terminated: [Int32] = []
    private var _pkillCount = 0

    init(processes: [VibeProcessEntry], hasSimulator: Bool = false) {
        self.processes = processes
        self.hasSimulator = hasSimulator
    }

    var terminated: Set<Int32> { lock.withLock { Set(_terminated) } }
    var pkillCount: Int { lock.withLock { _pkillCount } }

    func shutdownSimulators() async -> Bool { hasSimulator }
    func listProcesses() async -> [VibeProcessEntry] { processes }
    func terminate(pid: Int32) -> Bool {
        lock.withLock { _terminated.append(pid) }
        return true
    }
    func pkillGitFsmonitors() async { lock.withLock { _pkillCount += 1 } }
}

final class VibeCodingAndDeveloperPurgeTests: XCTestCase {
    private func entry(_ pid: Int32, ppid: Int32 = 500, etime: String = "01:00", _ command: String) -> VibeProcessEntry {
        VibeProcessEntry(pid: pid, ppid: ppid, etime: etime, command: command)
    }

    func testVibeBoostResultModel() {
        let result = VibeBoostResult(
            simulatorTerminated: true,
            gitFsmonitorsKilled: 2,
            oldClaudeProcessesKilled: 3,
            orphanMcpProcessesKilled: 1,
            summary: "Test Summary"
        )

        XCTAssertTrue(result.simulatorTerminated)
        XCTAssertEqual(result.gitFsmonitorsKilled, 2)
        XCTAssertEqual(result.oldClaudeProcessesKilled, 3)
        XCTAssertEqual(result.orphanMcpProcessesKilled, 1)
        XCTAssertEqual(result.totalActionsCount, 7)
        XCTAssertEqual(result.summary, "Test Summary")
    }

    func testBoostOnIdleMachineTouchesNothingAndSaysSo() async {
        let control = FakeVibeProcessControl(processes: [entry(10, "/bin/zsh")])
        let result = await VibeCodingBoostService(processControl: control).boostSystem()

        XCTAssertTrue(control.terminated.isEmpty)
        XCTAssertEqual(result.totalActionsCount, 0)
        XCTAssertEqual(result.summary, "Système déjà optimal : aucun processus résiduel.")
    }

    func testBoostKillsOnlyStaleClaudeTreesFsmonitorsAndOrphanMcps() async {
        let control = FakeVibeProcessControl(processes: [
            entry(20, etime: "11:00:00", "/Users/me/.local/share/claude/versions/2.1.0/claude"),
            entry(21, ppid: 20, "node mcp-server.js"),
            entry(22, ppid: 21, "python helper.py"),
            entry(30, etime: "02:00:00", "/Users/me/.local/share/claude/versions/2.1.0/claude"),
            entry(40, "git fsmonitor--daemon run"),
            entry(50, ppid: 1, "node /opt/yutu/server.js"),
            entry(51, ppid: 42, "node /opt/yutu/server.js")
        ], hasSimulator: true)

        let result = await VibeCodingBoostService(processControl: control).boostSystem()

        XCTAssertEqual(control.terminated, [20, 21, 22, 40, 50])
        XCTAssertEqual(control.pkillCount, 1)
        XCTAssertTrue(result.simulatorTerminated)
        XCTAssertEqual(result.gitFsmonitorsKilled, 1)
        XCTAssertEqual(result.oldClaudeProcessesKilled, 3)
        XCTAssertEqual(result.orphanMcpProcessesKilled, 1)
    }

    func testClaudeAppAndAntigravityAreNeverSelected() {
        let processes = [
            entry(1, etime: "3-00:00:00", "/Applications/Claude.app/Contents/MacOS/Claude"),
            entry(2, etime: "3-00:00:00", "/Applications/Claude.app/Contents/MacOS/Claude --type=renderer"),
            entry(3, etime: "3-00:00:00", "/Applications/Antigravity.app/claude.app/Contents/MacOS/claude"),
            entry(4, etime: "3-00:00:00", "/x/claude.app/Contents/MacOS/claude"),
            entry(5, ppid: 4, "/Applications/Antigravity.app/helper"),
            entry(6, ppid: 1, "antigravity episodic-memory")
        ]

        XCTAssertEqual(VibeCodingBoostService.oldClaudeSessionPids(in: processes), [4])
        XCTAssertTrue(VibeCodingBoostService.orphanMcpPids(in: processes).isEmpty)
    }

    func testElapsedTimeThreshold() {
        XCTAssertTrue(VibeCodingBoostService.isElapsedAtLeast10Hours("1-00:00:01"))
        XCTAssertTrue(VibeCodingBoostService.isElapsedAtLeast10Hours("10:00:00"))
        XCTAssertFalse(VibeCodingBoostService.isElapsedAtLeast10Hours("09:59:59"))
        XCTAssertFalse(VibeCodingBoostService.isElapsedAtLeast10Hours("59:59"))
    }

    func testParsesPsOutput() {
        let output = """
          PID  PPID     ELAPSED COMMAND
            1     0  3-01:02:03 /sbin/launchd
          420     1       05:12 /usr/bin/git fsmonitor--daemon run --detach
        """
        let entries = VibeCodingBoostService.parseProcessTable(output)

        XCTAssertEqual(entries, [
            VibeProcessEntry(pid: 1, ppid: 0, etime: "3-01:02:03", command: "/sbin/launchd"),
            VibeProcessEntry(pid: 420, ppid: 1, etime: "05:12", command: "/usr/bin/git fsmonitor--daemon run --detach")
        ])
    }
}
