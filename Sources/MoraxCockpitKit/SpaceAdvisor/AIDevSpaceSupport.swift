import Darwin
import Foundation

/// Where the AI and developer tools keep their data, relative to the home folder unless
/// stated otherwise. Paths only: every row still proves the data is unused before it is offered.
public enum AIDevSpacePaths {
    /// Parent of Claude Code's per-user temporary folders (`claude-<uid>`).
    public static let temporaryRoot = "/private/tmp"
    /// Prefix of the per-user folder holding one folder per project, then one per session.
    public static let scratchpadFolderPrefix = "claude-"
    /// Claude Code's registry of running sessions: one `<pid>.json` per session.
    public static let claudeSessionRegistry = ".claude/sessions"
    public static let codexHome = ".codex"
    /// Rollout transcripts, `sessions/YYYY/MM/DD/rollout-*.jsonl`.
    public static let codexSessions = "sessions"
    /// Worktrees Codex creates, `worktrees/<name>/<repository>`.
    public static let codexWorktrees = "worktrees"
    /// Claude desktop's virtual machine bundles (Cowork).
    public static let claudeVMBundles = "Library/Application Support/Claude/vm_bundles"
    /// Folders where package managers and container tools get installed. A Finder-launched
    /// app has a minimal PATH, so tools are looked up here and run with this PATH.
    public static let toolDirectories = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"
    ]
    /// Home-relative tool folders (uv's installer, pnpm's standalone install, npm globals).
    public static let homeToolDirectories = [".local/bin", ".cargo/bin", "Library/pnpm", ".npm-global/bin"]

    public static func scratchpadRoot(uid: uid_t = getuid()) -> URL {
        URL(fileURLWithPath: temporaryRoot).appendingPathComponent("\(scratchpadFolderPrefix)\(uid)")
    }
}

/// Thresholds of the AI and developer categories.
public enum AIDevSpaceThresholds {
    /// A scratchpad touched more recently than this may belong to a session that is
    /// starting or was just resumed: never offered.
    public static let scratchpadQuietPeriod: TimeInterval = 24 * 60 * 60
    /// Codex sessions and worktrees touched within this window are left alone.
    public static let codexAgeWindow: TimeInterval = 7 * 24 * 60 * 60
    /// Rows below this size are noise (hundreds of empty scratchpads).
    public static let minimumRowBytes: Int64 = 1024 * 1024
    /// Longest a native cleanup command may run.
    public static let nativeCommandTimeout: TimeInterval = 15 * 60
    /// Longest a read-only probe (`colima status`, `pnpm store path`) may run.
    public static let probeTimeout: TimeInterval = 30
}

/// Output of an external command.
public struct SpaceCommandOutput: Sendable, Equatable {
    public let status: Int32
    public let standardOutput: String
    public let standardError: String

    public init(status: Int32, standardOutput: String, standardError: String = "") {
        self.status = status
        self.standardOutput = standardOutput
        self.standardError = standardError
    }

    public var isSuccess: Bool { status == 0 }
}

/// Every external command of the AI and developer categories goes through this, so
/// tests never run a real package manager, Docker or Colima.
public protocol SpaceCommandRunning: Sendable {
    /// Executable for `tool`, or `nil` when it is not installed.
    func executable(named tool: String) -> URL?
    /// Runs a command; `nil` when it could not be launched or timed out.
    func run(_ executable: URL, arguments: [String], timeout: TimeInterval) -> SpaceCommandOutput?
    /// Command lines of the running processes, or `nil` when they cannot be read
    /// (callers must then treat every tool as possibly running).
    func runningCommandLines() -> [String]?
}

/// Real commands, with the PATH of the tool folders above.
public struct SystemSpaceCommandRunner: SpaceCommandRunning {
    private let searchDirectories: [String]

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let homeDirectories = AIDevSpacePaths.homeToolDirectories.map {
            homeDirectory.appendingPathComponent($0).path
        }
        searchDirectories = AIDevSpacePaths.toolDirectories + homeDirectories
    }

    public func executable(named tool: String) -> URL? {
        searchDirectories
            .map { URL(fileURLWithPath: $0).appendingPathComponent(tool) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public func run(_ executable: URL, arguments: [String], timeout: TimeInterval) -> SpaceCommandOutput? {
        var environment = ProcessInfo.processInfo.environment
        // `#!/usr/bin/env node` scripts and colima's call to limactl need these folders.
        environment["PATH"] = searchDirectories.joined(separator: ":")
        guard let output = try? PipedCommand.runBlocking(
            executable,
            arguments: arguments,
            environment: environment,
            timeout: timeout
        ) else { return nil }
        return SpaceCommandOutput(
            status: output.status,
            standardOutput: output.standardOutput,
            standardError: output.standardError
        )
    }

    public func runningCommandLines() -> [String]? {
        guard let output = run(
            URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-axww", "-o", "args="],
            timeout: AIDevSpaceThresholds.probeTimeout
        ), output.isSuccess else { return nil }
        return output.standardOutput.split(separator: "\n").map(String.init)
    }
}

/// Claude Code sessions that are running, from its session registry.
public enum ClaudeSessionRegistry {
    /// Session ids whose registered process is alive, or `nil` when the registry cannot be
    /// read (callers must then treat every session as possibly running).
    public static func liveSessionIDs(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isAlive: (Int32) -> Bool = ClaudeSessionRegistry.isProcessAlive
    ) -> Set<String>? {
        let registry = homeDirectory.appendingPathComponent(AIDevSpacePaths.claudeSessionRegistry)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: registry.path) else { return nil }
        var live = Set<String>()
        for name in names where name.hasSuffix(".json") {
            let file = registry.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file) else {
                // Gone since the listing: that session ended. Unreadable: unknown.
                if FileManager.default.fileExists(atPath: file.path) { return nil }
                continue
            }
            guard let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
            if isAlive(entry.pid) { live.insert(entry.sessionId.lowercased()) }
        }
        return live
    }

    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private struct Entry: Decodable {
        let pid: Int32
        let sessionId: String
    }
}

/// Size and most recent activity of a folder, read in one walk.
public struct FolderFootprint: Sendable, Equatable {
    public let bytes: Int64
    /// Newest modification date of the folder or anything inside it.
    public let newestModification: Date?

    public init(bytes: Int64, newestModification: Date?) {
        self.bytes = bytes
        self.newestModification = newestModification
    }

    public static func measure(_ url: URL) -> FolderFootprint {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey, .contentModificationDateKey]
        var newest = FilePaths.modificationDate(of: url)
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else {
            return FolderFootprint(bytes: 0, newestModification: newest)
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)) else { continue }
            if let date = values.contentModificationDate, date > (newest ?? .distantPast) { newest = date }
            if values.isRegularFile == true {
                total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            }
        }
        return FolderFootprint(bytes: total, newestModification: newest)
    }
}

/// French wording of an age.
enum AIDevAge {
    static func label(since date: Date?, now: Date) -> String {
        guard let date else { return String(localized: "date inconnue") }
        let days = Int(max(0, now.timeIntervalSince(date)) / 86_400)
        switch days {
        case 0: return String(localized: "aujourd'hui")
        case 1: return String(localized: "il y a 1 jour")
        default: return String(localized: "il y a \(days) jours")
        }
    }
}
