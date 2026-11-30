import Foundation
import AppKit

public struct VibeBoostResult: Sendable, Equatable {
    public let simulatorTerminated: Bool
    public let gitFsmonitorsKilled: Int
    public let oldClaudeProcessesKilled: Int
    public let orphanMcpProcessesKilled: Int
    public let summary: String

    public init(
        simulatorTerminated: Bool,
        gitFsmonitorsKilled: Int,
        oldClaudeProcessesKilled: Int,
        orphanMcpProcessesKilled: Int,
        summary: String
    ) {
        self.simulatorTerminated = simulatorTerminated
        self.gitFsmonitorsKilled = gitFsmonitorsKilled
        self.oldClaudeProcessesKilled = oldClaudeProcessesKilled
        self.orphanMcpProcessesKilled = orphanMcpProcessesKilled
        self.summary = summary
    }

    public var totalActionsCount: Int {
        (simulatorTerminated ? 1 : 0) + gitFsmonitorsKilled + oldClaudeProcessesKilled + orphanMcpProcessesKilled
    }
}

/// One row of `ps -axo pid,ppid,etime,command`.
public struct VibeProcessEntry: Sendable, Equatable {
    public let pid: Int32
    public let ppid: Int32
    public let etime: String
    public let command: String

    public init(pid: Int32, ppid: Int32, etime: String, command: String) {
        self.pid = pid
        self.ppid = ppid
        self.etime = etime
        self.command = command
    }
}

/// Everything the boost does to the machine. Injected so tests never touch real processes.
public protocol VibeProcessControlling: Sendable {
    /// Quits Simulator.app and shuts every simulator down. True when Simulator.app was running.
    func shutdownSimulators() async -> Bool
    func listProcesses() async -> [VibeProcessEntry]
    /// Sends SIGTERM. True when the signal was delivered.
    func terminate(pid: Int32) -> Bool
    /// Catch-all for fsmonitor daemons that `listProcesses` missed.
    func pkillGitFsmonitors() async
}

/// Production process layer: real `ps`, `kill`, `simctl` and `pkill`.
public struct SystemVibeProcessControl: VibeProcessControlling {
    private static let simulatorShutdownTimeout: TimeInterval = 15
    private static let pkillTimeout: TimeInterval = 5
    private static let psTimeout: TimeInterval = 10

    public init() {}

    public func shutdownSimulators() async -> Bool {
        let hadSimulator = await MainActor.run {
            let simApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.iphonesimulator")
            simApps.forEach { $0.terminate() }
            return !simApps.isEmpty
        }
        _ = try? await ProcessRunner.shared.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
            arguments: ["simctl", "shutdown", "all"],
            timeout: Self.simulatorShutdownTimeout
        )
        return hadSimulator
    }

    public func listProcesses() async -> [VibeProcessEntry] {
        guard let result = try? await ProcessRunner.shared.run(
            executableURL: URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-axo", "pid,ppid,etime,command"],
            timeout: Self.psTimeout
        ) else {
            return []
        }
        return VibeCodingBoostService.parseProcessTable(result.standardOutput)
    }

    public func terminate(pid: Int32) -> Bool {
        kill(pid, SIGTERM) == 0
    }

    public func pkillGitFsmonitors() async {
        _ = try? await ProcessRunner.shared.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/pkill"),
            arguments: ["-f", VibeCodingBoostService.gitFsmonitorMarker],
            timeout: Self.pkillTimeout
        )
    }
}

public final class VibeCodingBoostService: Sendable {
    public static let shared = VibeCodingBoostService()

    static let gitFsmonitorMarker = "git fsmonitor--daemon"
    /// Claude CLI sessions running at least this long are considered abandoned.
    static let staleClaudeSessionHours = 10
    static let claudeAppBinary = "/Applications/Claude.app/Contents/MacOS/Claude"
    static let orphanMcpKeywords = [
        "ResolvePython",
        "yutu",
        "davinci-resolve-mcp",
        "hygglo-mcp",
        "morax-capture-mcp",
        "episodic-memory"
    ]

    private let processControl: any VibeProcessControlling

    public init(processControl: any VibeProcessControlling = SystemVibeProcessControl()) {
        self.processControl = processControl
    }

    /// Executes the Vibe Coding system boost:
    /// - Quits Simulator.app and executes `simctl shutdown all`
    /// - Kills running `git fsmonitor--daemon` processes
    /// - Kills old background Claude Code CLI sessions (>= 10h) without touching Antigravity or the main Claude.app GUI
    /// - Kills orphan MCP processes (ppid == 1)
    public func boostSystem() async -> VibeBoostResult {
        let simTerminated = await processControl.shutdownSimulators()

        let fsmonitorPids = Self.gitFsmonitorPids(in: await processControl.listProcesses())
        let gitFsmonitorsKilled = terminate(fsmonitorPids)
        await processControl.pkillGitFsmonitors()

        let allProcesses = await processControl.listProcesses()
        let oldClaudeKilled = terminate(Self.oldClaudeSessionPids(in: allProcesses))
        let orphanMcpKilled = terminate(Self.orphanMcpPids(in: allProcesses))

        return VibeBoostResult(
            simulatorTerminated: simTerminated,
            gitFsmonitorsKilled: gitFsmonitorsKilled,
            oldClaudeProcessesKilled: oldClaudeKilled,
            orphanMcpProcessesKilled: orphanMcpKilled,
            summary: Self.summary(
                simulatorTerminated: simTerminated,
                gitFsmonitorsKilled: gitFsmonitorsKilled,
                oldClaudeKilled: oldClaudeKilled,
                orphanMcpKilled: orphanMcpKilled
            )
        )
    }

    private func terminate(_ pids: Set<Int32>) -> Int {
        pids.filter { processControl.terminate(pid: $0) }.count
    }

    // MARK: - Pure selection logic

    static func summary(
        simulatorTerminated: Bool,
        gitFsmonitorsKilled: Int,
        oldClaudeKilled: Int,
        orphanMcpKilled: Int
    ) -> String {
        var parts: [String] = []
        if simulatorTerminated {
            parts.append(String(localized: "Simulateur éteint"))
        }
        if gitFsmonitorsKilled > 0 {
            parts.append(gitFsmonitorsKilled > 1
                ? String(localized: "\(gitFsmonitorsKilled) git fsmonitors arrêtés")
                : String(localized: "\(gitFsmonitorsKilled) git fsmonitor arrêté"))
        }
        if oldClaudeKilled > 0 {
            parts.append(oldClaudeKilled > 1
                ? String(localized: "\(oldClaudeKilled) process Claude CLI (>10h) purgés")
                : String(localized: "\(oldClaudeKilled) process Claude CLI (>10h) purgé"))
        }
        if orphanMcpKilled > 0 {
            parts.append(orphanMcpKilled > 1
                ? String(localized: "\(orphanMcpKilled) MCP orphelins nettoyés")
                : String(localized: "\(orphanMcpKilled) MCP orphelin nettoyé"))
        }
        return parts.isEmpty
            ? String(localized: "Système déjà optimal : aucun processus résiduel.")
            : parts.joined(separator: ", ") + "."
    }

    static func parseProcessTable(_ output: String) -> [VibeProcessEntry] {
        output.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("PID") else { return nil }
            let parts = trimmed.split(maxSplits: 3, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 4, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { return nil }
            return VibeProcessEntry(pid: pid, ppid: ppid, etime: String(parts[2]), command: String(parts[3]))
        }
    }

    /// Parses etime format `[[dd-]hh:]mm:ss` to check if elapsed time >= 10 hours.
    static func isElapsedAtLeast10Hours(_ etime: String) -> Bool {
        // If it contains '-', there is at least 1 day (>= 24h)
        if etime.contains("-") {
            return true
        }
        let parts = etime.split(separator: ":")
        guard parts.count >= 3, let hours = Int(parts[0]) else { return false }
        return hours >= staleClaudeSessionHours
    }

    static func gitFsmonitorPids(in processes: [VibeProcessEntry]) -> Set<Int32> {
        Set(processes.filter { $0.command.contains(gitFsmonitorMarker) }.map(\.pid))
    }

    private static func isProtected(_ command: String) -> Bool {
        // STRICT GUARD: Antigravity and the main Claude GUI app MUST NEVER be killed
        command.localizedCaseInsensitiveContains("antigravity")
            || command == claudeAppBinary
            || command.hasPrefix(claudeAppBinary + " ")
    }

    /// Old Claude CLI sessions and their whole process trees.
    static func oldClaudeSessionPids(in processes: [VibeProcessEntry]) -> Set<Int32> {
        let roots = Set(processes.filter { proc in
            let cmd = proc.command
            guard !isProtected(cmd) else { return false }
            let isClaudeCLI = cmd.contains("claude.app/Contents/MacOS/claude")
                || cmd.contains("disclaimer")
                || cmd.contains("/.local/share/claude/versions/")
            return isClaudeCLI && isElapsedAtLeast10Hours(proc.etime)
        }.map(\.pid))
        guard !roots.isEmpty else { return [] }

        var allPids = roots
        var currentLevel = roots
        while !currentLevel.isEmpty {
            let children = processes.filter {
                currentLevel.contains($0.ppid) && !allPids.contains($0.pid) && !isProtected($0.command)
            }.map(\.pid)
            currentLevel = Set(children)
            allPids.formUnion(currentLevel)
        }
        return allPids
    }

    /// Known MCP servers left orphaned (`ppid == 1`) by a closed session.
    static func orphanMcpPids(in processes: [VibeProcessEntry]) -> Set<Int32> {
        Set(processes.filter { proc in
            guard proc.ppid == 1, !proc.command.localizedCaseInsensitiveContains("antigravity") else { return false }
            return orphanMcpKeywords.contains { proc.command.contains($0) }
        }.map(\.pid))
    }
}
