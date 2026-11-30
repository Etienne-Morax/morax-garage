import Foundation

/// « Alléger la mémoire » : the reviewed, user-confirmed extension of Mode Vibe.
///
/// Unlike `boostSystem()`, nothing here acts on its own: `plan()` only lists candidates,
/// none preselected, and `relieve(_:)` acts on the rows the user ticked, after re-checking
/// each one. Every process listing, signal and `colima` call goes through
/// `MemoryReliefSystemControlling`, so tests never touch a real process.
public protocol MemoryReliefSystemControlling: Sendable {
    func sampleProcesses() async -> [MemoryProcessSample]
    /// Pid of the frontmost application, if any.
    func frontmostApplicationPid() async -> Int32?
    /// Last time each Claude session wrote to its transcript. A pid missing from the result
    /// has no known activity date and is never offered.
    func lastActivityDates(forSessionPids pids: [Int32]) async -> [Int32: Date]
    /// Containers running in Colima; nil when it cannot be established (Colima not running,
    /// another runtime, a failed or timed-out check). Nil is treated as « containers running ».
    func runningColimaContainerCount() async -> Int?
    /// Swap in use and memory pressure (0…1).
    func memoryStatus() -> (swapUsedBytes: Int64, pressureFraction: Double?)
    /// Sends SIGTERM. True when the signal was delivered, which does not mean the process stopped.
    func terminate(pid: Int32) -> Bool
    /// Runs `colima stop`. True when the command succeeded.
    func stopColima() async -> Bool
    func sleep(seconds: TimeInterval) async
}

public enum MemoryReliefTarget: Sendable, Equatable {
    case claudeSession
    case colimaVM
    case orphanMCP
}

public struct MemoryReliefCandidate: Sendable, Equatable, Identifiable {
    /// Root pid and start time: a reused pid never matches an old row.
    public let id: String
    public let target: MemoryReliefTarget
    public let title: String
    /// What it is, in French, for the review list.
    public let detail: String
    /// Known idle time; nil when only the absence of activity during the measurement is known.
    public let idleSeconds: TimeInterval?
    public let ramBytes: Int64
    public let rootPid: Int32
    /// Root first, then descendants; empty for Colima, which is stopped through its CLI.
    public let pids: [Int32]
}

public struct MemoryReliefPlan: Sendable, Equatable {
    public let candidates: [MemoryReliefCandidate]
    /// Why nothing (or nothing more) is offered, in French.
    public let notes: [String]
}

public struct MemoryReliefReport: Sendable, Equatable {
    public struct Refusal: Sendable, Equatable {
        public let title: String
        public let reason: String
    }

    public let stopped: [MemoryReliefCandidate]
    public let refused: [Refusal]

    public var stoppedRAMBytes: Int64 { stopped.reduce(0) { $0 + $1.ramBytes } }
}

public final class MemoryReliefService: Sendable {
    /// Same threshold as Mode Vibe: a Claude session idle this long is considered abandoned.
    public static let idleSessionHours = VibeCodingBoostService.staleClaudeSessionHours
    /// Gap between the two activity samples.
    static let activitySampleInterval: TimeInterval = 2
    /// CPU time a whole session tree may use during the sample window and still count as idle.
    /// Measured on this Mac (28/11/2026): quiet sessions with ~23 processes use 11–20 ms per 2 s,
    /// working ones 150–300 ms.
    static let idleCPUNanosPerWindow: UInt64 = 60_000_000
    /// Disk bytes a process may move during the window and still count as idle.
    static let idleDiskBytesPerWindow: UInt64 = 64 * 1024
    /// A VM always ticks; with no container it stays under this share of one core.
    static let idleVMCPUFraction = 0.05
    static let idleVMDiskBytesPerWindow: UInt64 = 1024 * 1024
    /// Wait after signalling before checking what actually stopped.
    static let stopGracePeriod: TimeInterval = 3

    private let control: any MemoryReliefSystemControlling

    public init(control: any MemoryReliefSystemControlling) {
        self.control = control
    }

    // MARK: - Panel

    public func panelSnapshot(now: Date = Date()) async -> MemoryPanelSnapshot {
        let processes = await control.sampleProcesses()
        let status = control.memoryStatus()
        return MemoryPanelSnapshot(
            sampledAt: now,
            swapUsedBytes: status.swapUsedBytes,
            pressureFraction: status.pressureFraction,
            groups: MemoryConsumerClassifier.groups(from: processes)
        )
    }

    // MARK: - Plan

    public func plan(now: Date = Date()) async -> MemoryReliefPlan {
        let context = await gatherContext(now: now)
        return Self.plan(context)
    }

    struct Context: Sendable {
        var first: [MemoryProcessSample]
        var second: [MemoryProcessSample]
        var frontmostPid: Int32?
        var sessionActivity: [Int32: Date]
        var colimaContainers: Int?
        var now: Date
        var window: TimeInterval = MemoryReliefService.activitySampleInterval
    }

    private func gatherContext(now: Date) async -> Context {
        let first = await control.sampleProcesses()
        await control.sleep(seconds: Self.activitySampleInterval)
        let second = await control.sampleProcesses()
        let sessionPids = first.filter { MemoryConsumerClassifier.isClaudeCLI($0) }.map(\.pid)
        let hasColima = first.contains { MemoryConsumerClassifier.isColimaProcess($0.command) }
        return Context(
            first: first,
            second: second,
            frontmostPid: await control.frontmostApplicationPid(),
            sessionActivity: await control.lastActivityDates(forSessionPids: sessionPids),
            colimaContainers: hasColima ? await control.runningColimaContainerCount() : nil,
            now: now
        )
    }

    static func plan(_ context: Context) -> MemoryReliefPlan {
        var notes: [String] = []
        let sessions = sessionCandidates(context, notes: &notes)
        let colima = colimaCandidate(context, notes: &notes)
        let orphans = orphanMCPCandidates(context)
        let candidates = (sessions + [colima].compactMap { $0 } + orphans)
            .sorted { $0.ramBytes > $1.ramBytes }
        if candidates.isEmpty {
            notes.append(String(localized: "Rien à alléger : aucune session inactive depuis \(idleSessionHours) h, ni MCP orphelin au repos."))
        }
        return MemoryReliefPlan(candidates: candidates, notes: notes)
    }

    // MARK: Claude sessions

    private static func sessionCandidates(_ context: Context, notes: inout [String]) -> [MemoryReliefCandidate] {
        let byPid = Dictionary(context.first.map { ($0.pid, $0) }, uniquingKeysWith: { lhs, _ in lhs })
        let sessions = context.first.filter { MemoryConsumerClassifier.isClaudeCLI($0) }
        // The most recently active session is the one in use, whatever the window in front.
        let mostRecent = sessions
            .compactMap { session in context.sessionActivity[session.pid].map { (session.pid, $0) } }
            .max { $0.1 < $1.1 }?.0
        let idleThreshold = TimeInterval(idleSessionHours) * 3600
        var unknownActivity = 0

        let candidates: [MemoryReliefCandidate] = sessions.compactMap { session in
            guard session.pid != mostRecent else { return nil }
            guard !isInFrontmostTree(session.pid, frontmostPid: context.frontmostPid, byPid: byPid) else { return nil }
            guard let lastActivity = context.sessionActivity[session.pid] else {
                unknownActivity += 1
                return nil
            }
            let idle = context.now.timeIntervalSince(lastActivity)
            guard idle >= idleThreshold else { return nil }
            let tree = processTree(rootPid: session.pid, in: context.first)
            guard isIdle(tree: tree, context: context, cpuLimit: idleCPUNanosPerWindow, diskLimit: idleDiskBytesPerWindow) else {
                return nil
            }
            return MemoryReliefCandidate(
                id: identity(session),
                target: .claudeSession,
                title: String(localized: "Session Claude Code (pid \(session.pid))"),
                detail: String(localized: "Aucune écriture dans sa conversation depuis \(formatDuration(idle)), aucune activité CPU ni disque pendant la mesure. \(tree.count) processus avec ses MCP."),
                idleSeconds: idle,
                ramBytes: tree.reduce(0) { $0 + $1.footprintBytes },
                rootPid: session.pid,
                pids: tree.map(\.pid)
            )
        }
        if unknownActivity > 0 {
            notes.append(String(localized: "\(unknownActivity) session(s) Claude écartée(s) : dernière activité introuvable."))
        }
        return candidates
    }

    /// True when `pid` is the frontmost app or one of its descendants. The Claude desktop app
    /// hosts every session, so being in front says nothing about which one is in use: it is
    /// ignored and the most recently active session is excluded instead.
    static func isInFrontmostTree(_ pid: Int32, frontmostPid: Int32?, byPid: [Int32: MemoryProcessSample]) -> Bool {
        guard let frontmostPid else { return false }
        if let host = byPid[frontmostPid], host.command.hasPrefix(VibeCodingBoostService.claudeAppBinary) {
            return false
        }
        var current: Int32? = pid
        var visited: Set<Int32> = []
        while let candidate = current, candidate > 1, visited.insert(candidate).inserted {
            if candidate == frontmostPid { return true }
            current = byPid[candidate]?.ppid
        }
        return false
    }

    // MARK: Colima

    private static func colimaCandidate(_ context: Context, notes: inout [String]) -> MemoryReliefCandidate? {
        let kinds = MemoryConsumerClassifier.kinds(for: context.first)
        let colimaProcesses = context.first.filter { kinds[$0.pid] == .colimaVM }
        guard !colimaProcesses.isEmpty else { return nil }
        guard let containers = context.colimaContainers else {
            notes.append(String(localized: "Colima conservée : impossible de vérifier ses conteneurs."))
            return nil
        }
        guard containers == 0 else {
            notes.append(String(localized: "Colima conservée : \(containers) conteneur(s) en cours."))
            return nil
        }
        let cpuLimit = UInt64(idleVMCPUFraction * context.window * 1_000_000_000)
        guard isIdle(tree: colimaProcesses, context: context, cpuLimit: cpuLimit, diskLimit: idleVMDiskBytesPerWindow) else {
            notes.append(String(localized: "Colima conservée : la VM travaille encore."))
            return nil
        }
        let root = colimaProcesses.min { $0.pid < $1.pid } ?? colimaProcesses[0]
        return MemoryReliefCandidate(
            id: "colima-" + identity(root),
            target: .colimaVM,
            title: "VM Colima",
            detail: String(localized: "Aucun conteneur en cours. Arrêt par « colima stop » ; « colima start » la relance dans le même état."),
            idleSeconds: nil,
            ramBytes: colimaProcesses.reduce(0) { $0 + $1.footprintBytes },
            rootPid: root.pid,
            pids: []
        )
    }

    // MARK: Orphan MCP servers

    private static func orphanMCPCandidates(_ context: Context) -> [MemoryReliefCandidate] {
        context.first.compactMap { process in
            // Known executable required: a process whose binary cannot be read is not positively identified.
            guard process.ppid == 1, process.executablePath != nil,
                  !process.command.localizedCaseInsensitiveContains("antigravity"),
                  let keyword = VibeCodingBoostService.orphanMcpKeywords.first(where: { process.command.contains($0) })
            else { return nil }
            let tree = processTree(rootPid: process.pid, in: context.first)
            guard isIdle(tree: tree, context: context, cpuLimit: idleCPUNanosPerWindow, diskLimit: idleDiskBytesPerWindow) else {
                return nil
            }
            return MemoryReliefCandidate(
                id: identity(process),
                target: .orphanMCP,
                title: String(localized: "MCP orphelin \(keyword) (pid \(process.pid))"),
                detail: String(localized: "Sa session est fermée (parent disparu). Lancé il y a \(process.etime), aucune activité CPU ni disque pendant la mesure."),
                idleSeconds: nil,
                ramBytes: tree.reduce(0) { $0 + $1.footprintBytes },
                rootPid: process.pid,
                pids: tree.map(\.pid)
            )
        }
    }

    // MARK: Shared checks

    static func identity(_ process: MemoryProcessSample) -> String {
        "\(process.pid)-\(process.startTime.map(String.init) ?? "?")"
    }

    /// Root then descendants, never the Claude desktop app or Antigravity.
    static func processTree(rootPid: Int32, in processes: [MemoryProcessSample]) -> [MemoryProcessSample] {
        guard let root = processes.first(where: { $0.pid == rootPid }) else { return [] }
        var tree = [root]
        var seen: Set<Int32> = [rootPid]
        var level: Set<Int32> = [rootPid]
        while !level.isEmpty {
            let children = processes.filter { level.contains($0.ppid) && !seen.contains($0.pid) && !isProtected($0.command) }
            tree.append(contentsOf: children)
            level = Set(children.map(\.pid))
            seen.formUnion(level)
        }
        return tree
    }

    private static func isProtected(_ command: String) -> Bool {
        command.localizedCaseInsensitiveContains("antigravity") || command.hasPrefix(VibeCodingBoostService.claudeAppBinary)
    }

    /// Idle only when every process of the tree is present in both samples, with the same start
    /// time and readable counters, and used less than the limits in between. Anything unknown is busy.
    static func isIdle(tree: [MemoryProcessSample], context: Context, cpuLimit: UInt64, diskLimit: UInt64) -> Bool {
        guard !tree.isEmpty else { return false }
        let later = Dictionary(context.second.map { ($0.pid, $0) }, uniquingKeysWith: { lhs, _ in lhs })
        var cpu: UInt64 = 0
        var disk: UInt64 = 0
        for process in tree {
            guard let next = later[process.pid], next.startTime == process.startTime,
                  let cpuBefore = process.cpuTimeNanos, let cpuAfter = next.cpuTimeNanos,
                  let diskBefore = process.diskIOBytes, let diskAfter = next.diskIOBytes,
                  cpuAfter >= cpuBefore, diskAfter >= diskBefore
            else { return false }
            cpu += cpuAfter - cpuBefore
            disk += diskAfter - diskBefore
        }
        return cpu <= cpuLimit && disk <= diskLimit
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds / 3600)
        if hours >= 48 { return String(localized: "\(hours / 24) j") }
        if hours >= 1 { return "\(hours) h" }
        return "\(max(1, Int(seconds / 60))) min"
    }

    // MARK: - Relieve

    /// Acts only on the given rows, each re-checked against a fresh measurement first. Rows
    /// that changed, woke up or vanished since the plan are refused, not acted on.
    public func relieve(_ selected: [MemoryReliefCandidate], now: Date = Date()) async -> MemoryReliefReport {
        guard !selected.isEmpty else { return MemoryReliefReport(stopped: [], refused: []) }
        let fresh = Self.plan(await gatherContext(now: now))
        let freshById = Dictionary(fresh.candidates.map { ($0.id, $0) }, uniquingKeysWith: { lhs, _ in lhs })

        var acted: [MemoryReliefCandidate] = []
        var refused: [MemoryReliefReport.Refusal] = []
        for row in selected {
            guard let current = freshById[row.id] else {
                refused.append(.init(title: row.title, reason: String(localized: "a changé depuis la liste (redevenu actif, disparu ou remplacé)")))
                continue
            }
            switch current.target {
            case .colimaVM:
                if await control.stopColima() {
                    acted.append(current)
                } else {
                    refused.append(.init(title: current.title, reason: String(localized: "« colima stop » a échoué")))
                }
            case .claudeSession, .orphanMCP:
                if control.terminate(pid: current.rootPid) {
                    current.pids.dropFirst().forEach { _ = control.terminate(pid: $0) }
                    acted.append(current)
                } else {
                    refused.append(.init(title: current.title, reason: String(localized: "signal refusé par le système")))
                }
            }
        }
        guard !acted.isEmpty else { return MemoryReliefReport(stopped: [], refused: refused) }

        await control.sleep(seconds: Self.stopGracePeriod)
        let after = await control.sampleProcesses()
        var stopped: [MemoryReliefCandidate] = []
        for row in acted {
            if Self.isGone(row, in: after) {
                stopped.append(row)
            } else {
                refused.append(.init(title: row.title, reason: String(localized: "toujours en cours après \(Int(Self.stopGracePeriod)) s")))
            }
        }
        return MemoryReliefReport(stopped: stopped, refused: refused)
    }

    static func isGone(_ row: MemoryReliefCandidate, in processes: [MemoryProcessSample]) -> Bool {
        switch row.target {
        case .colimaVM:
            return !processes.contains { MemoryConsumerClassifier.isColimaProcess($0.command) }
        case .claudeSession, .orphanMCP:
            return !processes.contains { identity($0) == row.id }
        }
    }

    // MARK: - Wording

    public static func confirmationPrompt(for rows: [MemoryReliefCandidate]) -> String {
        let ram = ByteCountFormatter.string(fromByteCount: rows.reduce(0) { $0 + $1.ramBytes }, countStyle: .memory)
        return String(localized: "Arrêter \(rows.count) élément(s), environ \(ram) de RAM ? Une session arrêtée perd sa conversation en cours dans la fenêtre ; son historique reste sur le disque.")
    }

    public static func summaryLines(for report: MemoryReliefReport) -> [String] {
        var lines: [String] = []
        if report.stopped.isEmpty {
            lines.append(String(localized: "Rien n'a été arrêté."))
        } else {
            let ram = ByteCountFormatter.string(fromByteCount: report.stoppedRAMBytes, countStyle: .memory)
            lines.append(String(localized: "\(report.stopped.count) arrêté(s), environ \(ram) de RAM rendue."))
            lines.append(contentsOf: report.stopped.map { String(localized: "Arrêté : \($0.title)") })
        }
        lines.append(contentsOf: report.refused.map { String(localized: "Non arrêté : \($0.title) — \($0.reason)") })
        return lines
    }
}
