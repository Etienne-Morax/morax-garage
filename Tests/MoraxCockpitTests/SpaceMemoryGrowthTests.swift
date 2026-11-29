import Foundation
import Testing
@testable import MoraxCockpitKit

// Libérer l'espace v2, lot 4. Every system access goes through fakes: no process is listed,
// signalled or stopped, `colima` never runs, no notification is posted.

// MARK: - Fakes

private final class FakeReliefControl: MemoryReliefSystemControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [[MemoryProcessSample]]
    private let frontmost: Int32?
    private let activity: [Int32: Date]
    private let containers: Int?
    private let colimaStops: Bool
    private var _terminated: [Int32] = []
    private var _colimaStopCount = 0

    init(
        samples: [[MemoryProcessSample]],
        frontmost: Int32? = nil,
        activity: [Int32: Date] = [:],
        containers: Int? = nil,
        colimaStops: Bool = true
    ) {
        self.samples = samples
        self.frontmost = frontmost
        self.activity = activity
        self.containers = containers
        self.colimaStops = colimaStops
    }

    var terminated: [Int32] { lock.withLock { _terminated } }
    var colimaStopCount: Int { lock.withLock { _colimaStopCount } }

    /// Successive listings; the last one repeats.
    func sampleProcesses() async -> [MemoryProcessSample] {
        lock.withLock { samples.count > 1 ? samples.removeFirst() : samples[0] }
    }

    func frontmostApplicationPid() async -> Int32? { frontmost }
    func lastActivityDates(forSessionPids pids: [Int32]) async -> [Int32: Date] { activity.filter { pids.contains($0.key) } }
    func runningColimaContainerCount() async -> Int? { containers }
    func memoryStatus() -> (swapUsedBytes: Int64, pressureFraction: Double?) { (31 * 1024 * 1024 * 1024, 0.6) }

    func terminate(pid: Int32) -> Bool {
        lock.withLock { _terminated.append(pid) }
        return true
    }

    func stopColima() async -> Bool {
        lock.withLock { _colimaStopCount += 1 }
        return colimaStops
    }

    func sleep(seconds: TimeInterval) async {}
}

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let gib: Int64 = 1024 * 1024 * 1024
private let sessionExecutable = "/Users/me/Library/Application Support/Claude/claude-code/2.1.330/abc/claude.app/Contents/MacOS/claude"
private let sessionCommand = sessionExecutable + " --output-format stream-json"
private let launcherCommand = "/Applications/Claude.app/Contents/Helpers/disclaimer --pgroup -- " + sessionCommand
private let claudeApp = "/Applications/Claude.app/Contents/MacOS/Claude"

private func proc(
    _ pid: Int32,
    parent: Int32,
    _ command: String,
    ram: Int64 = 100 * 1024 * 1024,
    cpu: UInt64 = 1_000_000_000,
    disk: UInt64 = 1_000_000,
    etime: String = "12:00:00",
    executable: String? = nil
) -> MemoryProcessSample {
    MemoryProcessSample(
        pid: pid,
        ppid: parent,
        etime: etime,
        command: command,
        footprintBytes: ram,
        cpuTimeNanos: cpu,
        diskIOBytes: disk,
        startTime: UInt64(pid) * 1000,
        executablePath: executable ?? (command == sessionCommand ? sessionExecutable : "/usr/bin/" + (command.split(separator: " ").first.map(String.init) ?? "x"))
    )
}

/// Same process later, after `cpuDelta` nanoseconds of CPU and `diskDelta` bytes of I/O.
private func later(_ sample: MemoryProcessSample, cpuDelta: UInt64 = 0, diskDelta: UInt64 = 0) -> MemoryProcessSample {
    MemoryProcessSample(
        pid: sample.pid,
        ppid: sample.ppid,
        etime: sample.etime,
        command: sample.command,
        footprintBytes: sample.footprintBytes,
        cpuTimeNanos: sample.cpuTimeNanos.map { $0 + cpuDelta },
        diskIOBytes: sample.diskIOBytes.map { $0 + diskDelta },
        startTime: sample.startTime,
        executablePath: sample.executablePath
    )
}

private func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

// MARK: - Memory panel grouping

@Suite("Memory panel grouping")
struct MemoryPanelGroupingTests {
    @Test("groups sessions, Colima, ChatGPT and ResolvePy by footprint, launcher and desktop app excluded from sessions")
    func groupsByKind() {
        let processes = [
            proc(10, parent: 1, claudeApp, ram: 1 * gib),
            proc(11, parent: 10, launcherCommand, ram: 1),
            proc(12, parent: 11, sessionCommand, ram: 2 * gib),
            proc(13, parent: 12, "/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Resources/ResolvePython/ResolvePython -u x", ram: 50),
            proc(20, parent: 1, "/opt/homebrew/bin/limactl hostagent --pidfile /Users/me/.colima/_lima/colima/ha.pid", ram: 10),
            proc(21, parent: 1, "/System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine", ram: 8 * gib),
            proc(30, parent: 1, "/Applications/ChatGPT Classic.app/Contents/MacOS/ChatGPT Classic", ram: 7 * gib)
        ]
        let groups = MemoryConsumerClassifier.groups(from: processes)
        let byKind = Dictionary(uniqueKeysWithValues: groups.map { ($0.kind, $0) })

        #expect(byKind[.claudeSession]?.processCount == 1)
        #expect(byKind[.claudeSession]?.totalBytes == 2 * gib)
        #expect(byKind[.colimaVM]?.totalBytes == 8 * gib + 10)
        #expect(byKind[.chatGPT]?.totalBytes == 7 * gib)
        #expect(byKind[.resolvePython]?.processCount == 1)
        #expect(byKind[.other]?.processCount == 2)
        #expect(groups.first?.kind == .colimaVM)
        #expect(groups.last?.kind == .other)
    }

    @Test("a process merely carrying the Claude CLI path as an argument is not a session")
    func sessionIdentifiedByExecutable() {
        let launcher = proc(11, parent: 1, launcherCommand, executable: "/Applications/Claude.app/Contents/Helpers/disclaimer")
        let wrapper = proc(12, parent: 1, "/bin/zsh -c " + sessionCommand, executable: "/bin/zsh")
        let unknownExecutable = MemoryProcessSample(pid: 14, ppid: 1, etime: "1", command: sessionCommand, footprintBytes: 1,
                                                    cpuTimeNanos: 1, diskIOBytes: 1, startTime: 1, executablePath: nil)
        #expect([launcher, wrapper, unknownExecutable].allSatisfy { MemoryConsumerClassifier.kind(for: $0) != .claudeSession })
        #expect(MemoryConsumerClassifier.kind(for: proc(15, parent: 1, sessionCommand)) == .claudeSession)
    }

    @Test("a VM process is not attributed to Colima when Colima's host agent is not running")
    func virtualMachineWithoutColimaIsOther() {
        let vm = proc(21, parent: 1, "/System/Library/Frameworks/Virtualization.framework/com.apple.Virtualization.VirtualMachine")
        #expect(MemoryConsumerClassifier.kinds(for: [vm])[21] == .other)
    }
}

// MARK: - Alléger la mémoire

@Suite("Alléger la mémoire")
struct MemoryReliefTests {
    private func plan(_ first: [MemoryProcessSample], _ second: [MemoryProcessSample]? = nil, frontmost: Int32? = nil, activity: [Int32: Date] = [:], containers: Int? = nil) -> MemoryReliefPlan {
        MemoryReliefService.plan(.init(
            first: first,
            second: second ?? first.map { later($0) },
            frontmostPid: frontmost,
            sessionActivity: activity,
            colimaContainers: containers,
            now: now
        ))
    }

    @Test("the most recently active session is never listed, even when idle past the threshold")
    func mostRecentSessionNeverListed() {
        let old = proc(100, parent: 99, sessionCommand)
        let recent = proc(200, parent: 199, sessionCommand)
        let result = plan([old, recent], activity: [100: hoursAgo(30), 200: hoursAgo(11)])
        #expect(result.candidates.map(\.rootPid) == [100])
        #expect(result.candidates.allSatisfy { $0.rootPid != 200 })
    }

    @Test("a session inside the frontmost app's tree is never listed")
    func frontmostSessionNeverListed() {
        let terminal = proc(50, parent: 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")
        let shell = proc(51, parent: 50, "-zsh")
        let inFront = proc(52, parent: 51, sessionCommand)
        let other = proc(60, parent: 1, sessionCommand)
        let newest = proc(70, parent: 1, sessionCommand)
        let result = plan([terminal, shell, inFront, other, newest], frontmost: 50,
                          activity: [52: hoursAgo(40), 60: hoursAgo(40), 70: hoursAgo(1)])
        #expect(result.candidates.map(\.rootPid) == [60])
    }

    @Test("a session or any of its MCP children with recent CPU or I/O is never listed")
    func activeSessionNeverListed() {
        let busy = proc(100, parent: 1, sessionCommand)
        let busyChild = proc(101, parent: 100, "node mcp-server.js")
        let quietButChildWrites = proc(200, parent: 1, sessionCommand)
        let writingChild = proc(201, parent: 200, "node mcp-server.js")
        let newest = proc(300, parent: 1, sessionCommand)
        let first = [busy, busyChild, quietButChildWrites, writingChild, newest]
        let second = [
            later(busy, cpuDelta: 500_000_000), later(busyChild),
            later(quietButChildWrites), later(writingChild, diskDelta: 10 * 1024 * 1024),
            later(newest)
        ]
        let result = plan(first, second, activity: [100: hoursAgo(20), 200: hoursAgo(20), 300: hoursAgo(1)])
        #expect(result.candidates.isEmpty)
    }

    @Test("sessions with unknown activity, too recent activity, or unreadable counters are not offered")
    func unidentifiedSessionsNotOffered() {
        let unknown = proc(100, parent: 1, sessionCommand)
        let tooRecent = proc(200, parent: 1, sessionCommand)
        let noCounters = MemoryProcessSample(pid: 300, ppid: 1, etime: "1-00:00:00", command: sessionCommand,
                                             footprintBytes: gib, cpuTimeNanos: nil, diskIOBytes: nil, startTime: 3,
                                             executablePath: sessionExecutable)
        let newest = proc(400, parent: 1, sessionCommand)
        let result = plan([unknown, tooRecent, noCounters, newest],
                          activity: [200: hoursAgo(Double(MemoryReliefService.idleSessionHours) - 1), 300: hoursAgo(30), 400: hoursAgo(0.5)])
        #expect(result.candidates.isEmpty)
        #expect(result.notes.contains { $0.contains("dernière activité introuvable") })
    }

    @Test("an idle session is listed with its MCP children, idle time and summed RAM")
    func idleSessionListedWithTree() throws {
        let session = proc(100, parent: 99, sessionCommand, ram: gib)
        let mcp = proc(101, parent: 100, "node episodic-memory/mcp-server.js", ram: 200)
        let launcher = proc(99, parent: 10, launcherCommand)
        let app = proc(10, parent: 1, claudeApp)
        let newest = proc(500, parent: 1, sessionCommand)
        let result = plan([app, launcher, session, mcp, newest], frontmost: 10, activity: [100: hoursAgo(26), 500: hoursAgo(0.1)])
        let row = try #require(result.candidates.first)
        #expect(result.candidates.count == 1)
        #expect(row.pids == [100, 101])
        #expect(row.ramBytes == gib + 200)
        #expect(abs((row.idleSeconds ?? 0) - 26 * 3600) < 1)
        #expect(row.detail.contains("26 h"))
    }

    @Test("Colima is kept while a container runs or when containers cannot be checked")
    func colimaKeptWithContainers() {
        let hostAgent = proc(20, parent: 1, "/opt/homebrew/bin/limactl hostagent --pidfile /Users/me/.colima/_lima/colima/ha.pid", cpu: 5)
        let running = plan([hostAgent], containers: 3)
        #expect(running.candidates.isEmpty)
        #expect(running.notes.contains { $0.contains("3 conteneur") })

        let unknown = plan([hostAgent], containers: nil)
        #expect(unknown.candidates.isEmpty)
        #expect(unknown.notes.contains { $0.contains("impossible de vérifier") })
    }

    @Test("Colima without containers and at rest is offered, and stopped only through its CLI")
    func colimaOfferedWhenEmpty() async throws {
        let hostAgent = proc(20, parent: 1, "/opt/homebrew/bin/limactl hostagent --pidfile /Users/me/.colima/_lima/colima/ha.pid")
        let vm = proc(21, parent: 1, "/System/Library/Frameworks/Virtualization.framework/com.apple.Virtualization.VirtualMachine", ram: 8 * gib)
        let first = [hostAgent, vm]
        let control = FakeReliefControl(samples: [first, first.map { later($0) }, first, first.map { later($0) }, []], containers: 0)
        let service = MemoryReliefService(control: control)

        let offered = await service.plan(now: now)
        let row = try #require(offered.candidates.first)
        #expect(row.target == .colimaVM)
        #expect(row.ramBytes == 8 * gib + hostAgent.footprintBytes)

        let report = await service.relieve([row], now: now)
        #expect(control.colimaStopCount == 1)
        #expect(control.terminated.isEmpty)
        #expect(report.stopped.map(\.id) == [row.id])
    }

    @Test("orphan MCP servers: parent gone, known name, at rest")
    func orphanDetection() {
        let orphan = proc(40, parent: 1, "node /Users/me/.claude/plugins/episodic-memory/dist/mcp-server.js")
        let busyOrphan = proc(41, parent: 1, "/Applications/DaVinci Resolve/ResolvePython -u yutu")
        let attached = proc(42, parent: 300, "node /Users/me/.claude/plugins/episodic-memory/dist/mcp-server.js")
        let unknownOrphan = proc(43, parent: 1, "/usr/local/bin/some-daemon")
        let first = [orphan, busyOrphan, attached, unknownOrphan]
        let second = [later(orphan), later(busyOrphan, cpuDelta: 300_000_000), later(attached), later(unknownOrphan)]
        let result = plan(first, second)
        #expect(result.candidates.map(\.rootPid) == [40])
        #expect(result.candidates.first?.target == .orphanMCP)
    }

    @Test("a row that woke up after the list is refused without any signal; stopped and still-running rows are reported apart")
    func relieveRevalidatesAndReports() async throws {
        let sleepy = proc(100, parent: 1, sessionCommand)
        let wakesUp = proc(200, parent: 1, sessionCommand)
        let stubborn = proc(40, parent: 1, "node episodic-memory/mcp-server.js")
        let newest = proc(900, parent: 1, sessionCommand)
        let initial = [sleepy, wakesUp, stubborn, newest]
        let quiet = initial.map { later($0) }
        let afterWake = [later(sleepy), later(wakesUp, cpuDelta: 900_000_000), later(stubborn), later(newest)]
        let afterSignal = [stubborn, newest]
        let control = FakeReliefControl(
            samples: [initial, quiet, initial, afterWake, afterSignal],
            activity: [100: hoursAgo(20), 200: hoursAgo(20), 900: hoursAgo(0.2)]
        )
        let service = MemoryReliefService(control: control)
        let listed = await service.plan(now: now)
        #expect(Set(listed.candidates.map(\.rootPid)) == [100, 200, 40])

        let report = await service.relieve(listed.candidates, now: now)
        #expect(!control.terminated.contains(200))
        #expect(Set(control.terminated) == [100, 40])
        #expect(report.stopped.map(\.rootPid) == [100])
        #expect(report.refused.count == 2)
        let lines = MemoryReliefService.summaryLines(for: report)
        #expect(lines.contains { $0.contains("redevenu actif") })
        #expect(lines.contains { $0.contains("toujours en cours") })
    }

    @Test("nothing selected means nothing acted on")
    func emptySelectionDoesNothing() async {
        let control = FakeReliefControl(samples: [[proc(100, parent: 1, sessionCommand)]])
        let report = await MemoryReliefService(control: control).relieve([], now: now)
        #expect(report.stopped.isEmpty && report.refused.isEmpty)
        #expect(control.terminated.isEmpty)
    }

    @Test("confirmation shows the count and the RAM")
    func confirmationPrompt() {
        let row = MemoryReliefCandidate(id: "1-1", target: .orphanMCP, title: "MCP", detail: "", idleSeconds: nil,
                                        ramBytes: 2 * gib, rootPid: 1, pids: [1])
        let prompt = MemoryReliefService.confirmationPrompt(for: [row, row])
        #expect(prompt.contains("2 élément(s)"))
        #expect(prompt.contains("Go") || prompt.contains("GB"))
    }

    @Test("transcript folder naming and Colima socket parsing")
    func productionHelpers() {
        #expect(SystemMemoryReliefControl.transcriptFolderName(for: "/Users/me/Projects/app/.claude/worktrees/x-1")
                == "-Users-me-Projects-app--claude-worktrees-x-1")
        #expect(SystemMemoryReliefControl.dockerSocket(fromColimaStatus: #"{"runtime":"docker","docker_socket":"unix:///u/.colima/default/docker.sock"}"#)
                == "unix:///u/.colima/default/docker.sock")
        #expect(SystemMemoryReliefControl.dockerSocket(fromColimaStatus: #"{"runtime":"containerd","docker_socket":"unix:///x"}"#) == nil)
        #expect(SystemMemoryReliefControl.dockerSocket(fromColimaStatus: "not json") == nil)
    }
}

// MARK: - Growth

private final class MemoryGrowthStore: SpaceGrowthStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SpaceGrowthSample]

    init(_ samples: [SpaceGrowthSample] = []) { stored = samples }

    var samples: [SpaceGrowthSample] { lock.withLock { stored } }
    func load() -> [SpaceGrowthSample] { lock.withLock { stored } }
    func save(_ samples: [SpaceGrowthSample]) { lock.withLock { stored = samples } }
}

/// Blocks inside the first measurement until released, to observe overlap without sleeps.
private actor GatedMeasurer: SpaceSizeMeasuring {
    private var gate: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?
    private var hasEntered = false
    private var isGated = true
    private(set) var calls = 0

    func allocatedSize(atPath path: String) async -> Int64? {
        calls += 1
        if path.hasSuffix("missing") { return nil }
        if isGated {
            hasEntered = true
            entered?.resume()
            entered = nil
            await withCheckedContinuation { gate = $0 }
        }
        return 10 * gib
    }

    func swapUsedBytes() async -> Int64? { 3 * gib }

    func waitUntilEntered() async {
        if hasEntered { return }
        await withCheckedContinuation { entered = $0 }
    }

    func release() {
        isGated = false
        gate?.resume()
        gate = nil
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date) { current = date }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

@Suite("Growth per hotspot")
struct SpaceGrowthTests {
    private let hotspot = SpaceHotspot(id: "codex", title: "~/.codex", path: "/x/.codex")
    private let day: TimeInterval = 86400

    private func status(_ points: [(TimeInterval, Int64?)]) -> SpaceGrowthRate {
        let samples = points.map { offset, bytes in
            SpaceGrowthSample(date: now.addingTimeInterval(offset), sizes: bytes.map { ["codex": $0] } ?? [:])
        }
        return SpaceGrowthTracker.rates(for: [hotspot], samples: samples)[0]
    }

    private func expectRate(_ rate: SpaceGrowthRate, perDay expected: Int64, since: Date) {
        guard case .rate(let perDay, let start) = rate.status else {
            Issue.record("expected a rate, got \(rate.status)")
            return
        }
        #expect(abs(perDay - Double(expected)) < 1)
        #expect(start == since)
    }

    @Test("a single point gives a size and no rate")
    func singlePoint() {
        let rate = status([(0, 5 * gib)])
        #expect(rate.latestBytes == 5 * gib)
        #expect(rate.status == .firstMeasurement)
    }

    @Test("GB/day over the real time between points")
    func rateFromSeries() {
        let rate = status([(0, 10 * gib), (day / 4, 10 * gib + gib / 2), (day, 12 * gib)])
        expectRate(rate, perDay: 2 * gib, since: now)
    }

    @Test("gaps (folder absent at a measurement) stretch the span instead of inflating the rate")
    func gapsInSeries() {
        let rate = status([(0, 10 * gib), (day, nil), (2 * day, nil), (4 * day, 14 * gib)])
        expectRate(rate, perDay: gib, since: now)
    }

    @Test("growth is counted from the last cleanup")
    func sinceLastCleanup() {
        let rate = status([(0, 10 * gib), (day, 12 * gib), (2 * day, 3 * gib), (3 * day, 4 * gib)])
        expectRate(rate, perDay: gib, since: now.addingTimeInterval(2 * day))
    }

    @Test("a folder absent at the last measurement is reported missing")
    func missingFolder() {
        #expect(status([(0, 10 * gib), (day, nil)]).status == .missing)
        #expect(status([]).status == .missing)
    }

    @Test("points too close together give no rate yet")
    func tooShortSpan() {
        #expect(status([(0, gib), (600, 2 * gib)]).status == .firstMeasurement)
    }

    @Test("a measurement is skipped while the previous one runs, and not repeated before the interval, even after a relaunch")
    func measurementNeverOverlaps() async {
        let measurer = GatedMeasurer()
        let store = MemoryGrowthStore()
        let clock = MutableClock(now)
        let hotspots = [hotspot, SpaceHotspot(id: "gone", title: "gone", path: "/x/missing"), SpaceHotspot(id: SpaceHotspot.swapId, title: "Swap", path: nil)]
        let tracker = SpaceGrowthTracker(hotspots: hotspots, measurer: measurer, store: store, clock: { clock.now })

        let first = Task { await tracker.measureIfDue() }
        await measurer.waitUntilEntered()
        #expect(await tracker.measureIfDue() == .skippedAlreadyRunning)
        await measurer.release()
        #expect(await first.value == .measured)

        #expect(store.samples.count == 1)
        #expect(store.samples[0].sizes == ["codex": 10 * gib, SpaceHotspot.swapId: 3 * gib])
        #expect(await tracker.measureIfDue() == .notDue)

        let relaunched = SpaceGrowthTracker(hotspots: hotspots, measurer: measurer, store: store, clock: { clock.now })
        #expect(await relaunched.measureIfDue() == .notDue)

        clock.advance(SpaceGrowthTracker.measurementInterval)
        #expect(await relaunched.measureIfDue() == .measured)
        #expect(store.samples.count == 2)
    }

    @Test("the default hotspots use this user's scratchpad folder and include the swap")
    func defaultHotspots() {
        let hotspots = SpaceHotspot.defaults(home: URL(fileURLWithPath: "/Users/me"), uid: 777)
        #expect(hotspots.contains { $0.path == "/private/tmp/claude-777" })
        #expect(hotspots.contains { $0.id == SpaceHotspot.swapId && $0.path == nil })
        #expect(hotspots.filter { $0.path != nil }.count == 10)
    }
}

// MARK: - Free space alert

private final class FakeNotifier: FreeSpaceNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private let authorized: Bool
    private var _posts: [String] = []
    private var _authorizationChecks = 0

    init(authorized: Bool) { self.authorized = authorized }

    var posts: [String] { lock.withLock { _posts } }
    var authorizationChecks: Int { lock.withLock { _authorizationChecks } }

    func isAuthorized() async -> Bool {
        lock.withLock { _authorizationChecks += 1 }
        return authorized
    }

    func postLowSpaceAlert(title: String, body: String) async -> Bool {
        lock.withLock { _posts.append(body) }
        return true
    }
}

private final class MemoryAlertLog: FreeSpaceAlertLog, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date?
    func lastAttempt() -> Date? { lock.withLock { date } }
    func recordAttempt(_ date: Date) { lock.withLock { self.date = date } }
}

@Suite("Free space alert")
struct FreeSpaceGuardTests {

    @Test("fires once below the threshold, then stays quiet until the repeat interval has passed")
    func alertRateLimited() async {
        let log = MemoryAlertLog()
        let notifier = FakeNotifier(authorized: true)
        let clock = MutableClock(now)
        let guardian = FreeSpaceGuard(notifier: notifier, freeBytes: { 25 * gib }, thresholdGB: { 200 },
                                      log: log, clock: { clock.now })

        #expect(await guardian.check() == .notified)
        #expect(await guardian.check() == .rateLimited)
        clock.advance(FreeSpaceGuard.alertRepeatInterval - 60)
        #expect(await guardian.check() == .rateLimited)
        #expect(notifier.posts.count == 1)
        #expect(notifier.posts[0].contains("25 Go libres"))

        clock.advance(120)
        #expect(await guardian.check() == .notified)
        #expect(notifier.posts.count == 2)
    }

    @Test("no alert above the threshold or when free space is unknown")
    func noAlertAboveThreshold() async {
        let log = MemoryAlertLog()
        let notifier = FakeNotifier(authorized: true)
        let above = FreeSpaceGuard(notifier: notifier, freeBytes: { 300 * gib }, thresholdGB: { 200 }, log: log, clock: { now })
        let unknown = FreeSpaceGuard(notifier: notifier, freeBytes: { nil }, thresholdGB: { 200 }, log: log, clock: { now })
        #expect(await above.check() == .aboveThreshold)
        #expect(await unknown.check() == .unknownFreeSpace)
        #expect(notifier.posts.isEmpty)
        #expect(notifier.authorizationChecks == 0)
    }

    @Test("permission denied: nothing posted, no error, and the question is not asked at every check")
    func permissionDenied() async {
        let log = MemoryAlertLog()
        let notifier = FakeNotifier(authorized: false)
        let guardian = FreeSpaceGuard(notifier: notifier, freeBytes: { gib }, thresholdGB: { 200 }, log: log, clock: { now })
        #expect(await guardian.check() == .permissionDenied)
        #expect(await guardian.check() == .rateLimited)
        #expect(notifier.posts.isEmpty)
        #expect(notifier.authorizationChecks == 1)
    }

    @Test("the threshold is the existing disk buffer setting")
    func thresholdIsExistingSetting() {
        let value = FreeSpaceGuard.configuredThresholdGB()
        #expect(value >= AppSettings.minDiskBufferTargetGB && value <= AppSettings.maxDiskBufferTargetGB)
    }

    @Test("a sheet request is consumed once")
    @MainActor
    func sheetRequestConsumedOnce() {
        let request = SpaceSheetRequest()
        #expect(!request.consume())
        request.request()
        #expect(request.consume())
        #expect(!request.consume())
    }

    @Test("real notifications are never created under tests")
    @MainActor
    func noRealNotifierInTests() {
        #expect(TestEnvironmentGuard.isRunningTests)
        #expect(UserNotificationFreeSpaceNotifier.makeIfAvailable(onOpen: {}) == nil)
    }
}
