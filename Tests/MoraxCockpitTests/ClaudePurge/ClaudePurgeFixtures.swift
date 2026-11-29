import Foundation
@testable import MoraxCockpitKit

/// Builds throwaway git repositories, Claude worktree folders and registries inside a
/// temporary directory, so the purge is exercised against real files and real `git`.
enum ClaudePurgeFixture {
    struct CommandFailure: Error, CustomStringConvertible {
        let description: String
    }

    /// Runs `git` isolated from the user's global and system configuration.
    @discardableResult
    static func git(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = [
            "-c", "user.name=Morax Test",
            "-c", "user.email=test@example.invalid",
            "-c", "commit.gpgsign=false",
            "-c", "core.fsmonitor=false",
            "-c", "init.defaultBranch=main"
        ] + arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        process.environment = environment
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data: errorData, encoding: .utf8) ?? ""
            throw CommandFailure(description: "git \(arguments.joined(separator: " ")): \(message)")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Creates `url` as a git repository holding `trackedFiles`, committed, plus `.gitignore`.
    static func makeRepository(at url: URL, gitignore: String, trackedFiles: [String: String] = ["README.md": "fixture"]) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git(["init", "--quiet"], in: url)
        try write(gitignore, to: url.appendingPathComponent(".gitignore"))
        for (path, content) in trackedFiles {
            try write(content, to: url.appendingPathComponent(path))
        }
        try git(["add", "--all"], in: url)
        try git(["commit", "--quiet", "-m", "fixture"], in: url)
    }

    /// Adds a real git worktree at `<repository>/.claude/worktrees/<name>`.
    @discardableResult
    static func addClaudeWorktree(named name: String, to repository: URL) throws -> URL {
        let worktree = repository.appendingPathComponent(".claude/worktrees/\(name)")
        try git(["worktree", "add", "--quiet", "--detach", worktree.path], in: repository)
        return worktree
    }

    /// A directory that looks like a worktree to the locator: it holds a `.git` file.
    @discardableResult
    static func makeFakeWorktree(named name: String, in worktreesFolder: URL) throws -> URL {
        let worktree = worktreesFolder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try write("gitdir: /nonexistent/.git/worktrees/\(name)\n", to: worktree.appendingPathComponent(".git"))
        return worktree
    }

    /// Writes a Claude app worktree registry (`git-worktrees.json`) and returns its URL.
    static func writeRegistry(in directory: URL, entries: [(name: String, path: String, leasedBy: String?)], extraRoots: [String] = []) throws -> URL {
        var worktrees: [String: Any] = [:]
        for entry in entries {
            worktrees[entry.name] = [
                "name": entry.name,
                "path": entry.path,
                "leasedBy": entry.leasedBy as Any? ?? NSNull(),
                "baseRepo": "/unused",
                "branch": "claude/\(entry.name)"
            ]
        }
        let roots = Dictionary(uniqueKeysWithValues: extraRoots.map { ($0, 1) })
        let registry: [String: Any] = [
            "schemaVersion": 1,
            "worktrees": worktrees,
            "untrackedDirGc": ["roots": roots, "sightings": [String: Int]()]
        ]
        let url = directory.appendingPathComponent("git-worktrees.json")
        let data = try JSONSerialization.data(withJSONObject: registry, options: [.prettyPrinted])
        try data.write(to: url)
        return url
    }

    /// Writes `content` to `url`, creating intermediate directories.
    static func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    /// Writes a file of `byteCount` bytes, so measured sizes are not zero.
    static func writeBlob(byteCount: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x2A, count: byteCount).write(to: url)
    }

    static func setModificationDate(_ date: Date, of url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    /// Ages every file and folder under `url` (and `url` itself) to `date`.
    static func age(_ url: URL, to date: Date) throws {
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
            for case let item as URL in enumerator {
                try? setModificationDate(date, of: item)
            }
        }
        try setModificationDate(date, of: url)
    }

    static func exists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
    }

    /// `realpath(3)` of a file URL, so `/var` and `/private/var` compare equal.
    static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// Fixed process working directories and executables, standing in for libproc.
struct FixedWorkingDirectories: WorkingDirectoryProbing {
    let paths: Set<String>
    var executables: Set<String>? = []

    func workingDirectories() async -> Set<String>? {
        paths
    }

    func executablePaths() async -> Set<String>? {
        executables
    }
}

/// Simulator control that records actions instead of touching the real CoreSimulator.
actor RecordingSimulatorControl: SimulatorControlling {
    private let inventory: [SimulatorDevice]
    private let failingUDIDs: Set<String>
    private(set) var erasedUDIDs: [String] = []
    private(set) var deleteUnavailableCount = 0

    init(devices: [SimulatorDevice], failingUDIDs: Set<String> = []) {
        self.inventory = devices
        self.failingUDIDs = failingUDIDs
    }

    func devices() async throws -> [SimulatorDevice] {
        inventory
    }

    func erase(udid: String) async throws {
        if failingUDIDs.contains(udid) {
            throw ClaudePurgeFixture.CommandFailure(description: "Unable to erase \(udid)")
        }
        erasedUDIDs.append(udid)
    }

    func deleteUnavailable() async throws {
        deleteUnavailableCount += 1
    }
}
