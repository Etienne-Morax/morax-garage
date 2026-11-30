import Foundation

/// One process as the « Pourquoi l'espace revient » memory panel sees it: identity from
/// `ps`, memory and activity counters from `proc_pid_rusage`.
public struct MemoryProcessSample: Sendable, Equatable {
    public let pid: Int32
    public let ppid: Int32
    /// `ps` elapsed time, `[[dd-]hh:]mm:ss`.
    public let etime: String
    public let command: String
    /// Physical footprint (what Activity Monitor shows as « Mémoire »), not RSS: RSS hides
    /// the pages of idle processes that were swapped out, which are the ones that matter here.
    public let footprintBytes: Int64
    /// Cumulative CPU time in nanoseconds; nil when the counters could not be read.
    public let cpuTimeNanos: UInt64?
    /// Cumulative bytes read and written to disk; nil when unreadable.
    public let diskIOBytes: UInt64?
    /// Process start time (mach absolute); with the pid it identifies a process even after pid reuse.
    public let startTime: UInt64?
    /// Executable from `proc_pidpath`. Claude sessions and MCP servers are identified from it,
    /// never from the command line alone (another tool may carry the same path as an argument).
    public let executablePath: String?

    public init(
        pid: Int32,
        ppid: Int32,
        etime: String,
        command: String,
        footprintBytes: Int64,
        cpuTimeNanos: UInt64?,
        diskIOBytes: UInt64?,
        startTime: UInt64?,
        executablePath: String? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.etime = etime
        self.command = command
        self.footprintBytes = footprintBytes
        self.cpuTimeNanos = cpuTimeNanos
        self.diskIOBytes = diskIOBytes
        self.startTime = startTime
        self.executablePath = executablePath
    }
}

public enum MemoryConsumerKind: String, CaseIterable, Sendable, Codable {
    case claudeSession
    case colimaVM
    case chatGPT
    case resolvePython
    case other

    public var title: String {
        switch self {
        case .claudeSession: return String(localized: "Sessions Claude Code")
        case .colimaVM: return "VM Colima"
        case .chatGPT: return "ChatGPT"
        case .resolvePython: return "ResolvePy (MCP DaVinci)"
        case .other: return String(localized: "Autres")
        }
    }
}

public struct MemoryConsumerGroup: Sendable, Equatable, Identifiable {
    public var id: MemoryConsumerKind { kind }
    public let kind: MemoryConsumerKind
    public let totalBytes: Int64
    public let processCount: Int
    /// Largest processes of the group, by name, at most `MemoryConsumerClassifier.topProcessesPerGroup`.
    public let topProcesses: [NamedBytes]

    public struct NamedBytes: Sendable, Equatable, Hashable {
        public let name: String
        public let bytes: Int64
    }
}

/// What the memory panel shows: read once when it appears, never in a loop.
public struct MemoryPanelSnapshot: Sendable, Equatable {
    public let sampledAt: Date
    public let swapUsedBytes: Int64
    /// 0…1, as `memory_pressure` reports it; nil when unavailable.
    public let pressureFraction: Double?
    public let groups: [MemoryConsumerGroup]

    /// Same reading as the menu bar's « Pression mémoire » row.
    public var pressureLabel: String {
        guard let pressureFraction else { return String(localized: "inconnue") }
        return String(format: "%.0f %%", pressureFraction * 100)
    }
}

/// Pure classification of processes into the panel's groups.
public enum MemoryConsumerClassifier {
    static let topProcessesPerGroup = 3

    static let claudeCLIExecutableSuffix = "/claude.app/Contents/MacOS/claude"
    static let claudeCLIVersionsMarker = "/.local/share/claude/versions/"
    static let virtualMachineMarker = "com.apple.Virtualization.VirtualMachine"

    /// Kind of one process. The Virtualization.framework process cannot be tied to Colima
    /// on its own; `kinds(for:)` attributes it when that is unambiguous.
    public static func kind(for process: MemoryProcessSample) -> MemoryConsumerKind {
        if isClaudeCLI(process) { return .claudeSession }
        let command = process.command
        if isColimaProcess(command) { return .colimaVM }
        if command.contains("ResolvePython") || command.contains("ResolvePy ") || command.hasSuffix("ResolvePy") {
            return .resolvePython
        }
        if command.contains("/ChatGPT") && command.contains(".app/") { return .chatGPT }
        return .other
    }

    /// A Claude Code CLI session, identified by its executable: not its launcher (whose
    /// arguments repeat the CLI path), not the Claude desktop app, not an unknown executable.
    static func isClaudeCLI(_ process: MemoryProcessSample) -> Bool {
        guard let executable = process.executablePath else { return false }
        return executable.hasSuffix(claudeCLIExecutableSuffix) || executable.contains(claudeCLIVersionsMarker)
    }

    static func isColimaProcess(_ command: String) -> Bool {
        if command.contains("limactl") && command.contains("/.colima/") { return true }
        let executable = command.split(separator: " ").first.map(String.init) ?? command
        return executable.hasSuffix("/colima")
    }

    /// Kind per pid, with the single Virtualization.framework process attributed to Colima only
    /// when Colima's host agent runs and no other VM process exists (Claude's own VM uses the
    /// same framework).
    static func kinds(for processes: [MemoryProcessSample]) -> [Int32: MemoryConsumerKind] {
        var kinds: [Int32: MemoryConsumerKind] = [:]
        for process in processes {
            kinds[process.pid] = kind(for: process)
        }
        let colimaRuns = processes.contains { $0.command.contains("limactl") && $0.command.contains("hostagent") && $0.command.contains("/.colima/") }
        let vmProcesses = processes.filter { $0.command.contains(virtualMachineMarker) }
        if colimaRuns, vmProcesses.count == 1, let vm = vmProcesses.first {
            kinds[vm.pid] = .colimaVM
        }
        return kinds
    }

    public static func groups(from processes: [MemoryProcessSample]) -> [MemoryConsumerGroup] {
        let kinds = kinds(for: processes)
        var buckets: [MemoryConsumerKind: [MemoryProcessSample]] = [:]
        for process in processes {
            buckets[kinds[process.pid] ?? .other, default: []].append(process)
        }
        let groups: [MemoryConsumerGroup] = MemoryConsumerKind.allCases.compactMap { kind in
            guard let members = buckets[kind], !members.isEmpty else { return nil }
            return group(kind: kind, members: members)
        }
        // « Autres » last: it is a remainder, not a culprit.
        let named = groups.filter { $0.kind != .other }.sorted { $0.totalBytes > $1.totalBytes }
        return named + groups.filter { $0.kind == .other }
    }

    private static func group(kind: MemoryConsumerKind, members: [MemoryProcessSample]) -> MemoryConsumerGroup {
        var byName: [String: Int64] = [:]
        for member in members {
            byName[displayName(for: member.command), default: 0] += member.footprintBytes
        }
        let named: [MemoryConsumerGroup.NamedBytes] = byName.map { MemoryConsumerGroup.NamedBytes(name: $0.key, bytes: $0.value) }
        let sorted = named.sorted { lhs, rhs in
            lhs.bytes == rhs.bytes ? lhs.name < rhs.name : lhs.bytes > rhs.bytes
        }
        let total: Int64 = members.reduce(0) { $0 + $1.footprintBytes }
        return MemoryConsumerGroup(
            kind: kind,
            totalBytes: total,
            processCount: members.count,
            topProcesses: Array(sorted.prefix(topProcessesPerGroup))
        )
    }

    /// Short readable name: the `.app` bundle when there is one, else the executable's last component.
    static func displayName(for command: String) -> String {
        if let range = command.range(of: ".app/") {
            let bundlePath = command[..<range.lowerBound]
            if let name = bundlePath.split(separator: "/").last { return String(name) }
        }
        let executable = command.split(separator: " ").first.map(String.init) ?? command
        return (executable as NSString).lastPathComponent
    }
}
