import Foundation

/// What deleting a git worktree folder would lose.
public enum WorktreeWorkState: Sendable, Equatable {
    /// A process (a live agent session, a build) works inside it.
    case inUse
    /// Uncommitted or untracked changes: deleting the folder loses them.
    case uncommittedChanges
    /// Commits on no remote. They survive in the main repository's refs, but are not backed up.
    case unpushedCommits(Int)
    /// Everything is committed and pushed.
    case saved
    /// git cannot read it (registration gone, corrupt, timed out): its content is unverified.
    case unreadable
}

/// Asks git what a worktree holds before the Cleanup tab offers to trash it.
///
/// The folder's own modification date says nothing about the work inside, which is how
/// worktrees with live sessions or unsaved changes reached the Trash.
public struct GitWorktreeWorkInspector: Sendable {
    private let workingDirectories: Set<String>
    private let gitExecutable: URL
    /// `git status` on a large worktree can be slow; past this the state counts as unreadable.
    private static let gitTimeout: TimeInterval = 20

    /// - Parameter workingDirectories: working directories of running processes, read
    ///   once per scan; `nil` reads them now.
    public init(
        workingDirectories: Set<String>? = nil,
        gitExecutable: URL = URL(fileURLWithPath: "/usr/bin/git")
    ) {
        self.workingDirectories = workingDirectories
            ?? ProcessWorkingDirectoryProbe.readProcessPaths()?.workingDirectories
            ?? []
        self.gitExecutable = gitExecutable
    }

    public func state(of worktree: URL) -> WorktreeWorkState {
        if WorkingDirectoryUse.isInUse(worktree.path, workingDirectories: workingDirectories) {
            return .inUse
        }
        guard let status = git(["status", "--porcelain", "--untracked-files=normal"], in: worktree) else {
            return .unreadable
        }
        if !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .uncommittedChanges
        }
        guard let countText = git(["rev-list", "--count", "HEAD", "--not", "--remotes"], in: worktree),
              let unpushed = Int(countText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .unreadable
        }
        return unpushed > 0 ? .unpushedCommits(unpushed) : .saved
    }

    /// Output of a successful git command, `nil` on any failure.
    private func git(_ arguments: [String], in worktree: URL) -> String? {
        var environment = ProcessInfo.processInfo.environment
        // A read-only look: no index refresh written, no fsmonitor daemon spawned.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        let output = try? PipedCommand.runBlocking(
            gitExecutable,
            arguments: ["-C", worktree.path, "-c", "core.fsmonitor=false"] + arguments,
            environment: environment,
            timeout: Self.gitTimeout
        )
        guard let output, output.status == 0 else { return nil }
        return output.standardOutput
    }
}
