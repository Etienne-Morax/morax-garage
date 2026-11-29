import XCTest
import Foundation
@testable import MoraxCockpitKit

/// The Cleanup tab trashed Claude worktrees on the strength of their folder date alone.
/// These tests pin down what it must now ask git before offering one.
final class WorktreeWorkInspectorTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("worktree_inspector_\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        try super.tearDownWithError()
    }

    private func makeRepositoryWithWorktree() throws -> URL {
        let repository = tempDir.appendingPathComponent("repo")
        try ClaudePurgeFixture.makeRepository(at: repository, gitignore: "node_modules/\n")
        return try ClaudePurgeFixture.addClaudeWorktree(named: "agent", to: repository)
    }

    func testUntrackedFileCountsAsUncommittedChanges() throws {
        let worktree = try makeRepositoryWithWorktree()
        try ClaudePurgeFixture.write("draft", to: worktree.appendingPathComponent("notes.md"))

        let state = GitWorktreeWorkInspector(workingDirectories: []).state(of: worktree)

        XCTAssertEqual(state, .uncommittedChanges)
    }

    func testIgnoredBuildOutputIsNotWork() throws {
        let worktree = try makeRepositoryWithWorktree()
        try ClaudePurgeFixture.write("{}", to: worktree.appendingPathComponent("node_modules/pkg/index.js"))

        let state = GitWorktreeWorkInspector(workingDirectories: []).state(of: worktree)

        // The fixture repository has no remote: its one commit is on no remote.
        XCTAssertEqual(state, .unpushedCommits(1))
    }

    func testWorktreeUsedByAProcessIsInUse() throws {
        let worktree = try makeRepositoryWithWorktree()
        let sessionDirectory = worktree.appendingPathComponent("Sources").path

        let state = GitWorktreeWorkInspector(workingDirectories: [sessionDirectory]).state(of: worktree)

        XCTAssertEqual(state, .inUse)
    }

    func testFolderGitCannotReadIsUnreadable() throws {
        let worktree = try ClaudePurgeFixture.makeFakeWorktree(
            named: "orphan",
            in: tempDir.appendingPathComponent(".claude/worktrees")
        )

        let state = GitWorktreeWorkInspector(workingDirectories: []).state(of: worktree)

        XCTAssertEqual(state, .unreadable)
    }

    func testOnlyLiveOrUnsavedWorktreesAreBlocked() {
        XCTAssertEqual(ClaudeCodeScanner.risk(of: .inUse).0, .blocked)
        XCTAssertEqual(ClaudeCodeScanner.risk(of: .uncommittedChanges).0, .blocked)
        XCTAssertEqual(ClaudeCodeScanner.risk(of: .unpushedCommits(2)).0, .destructive)
        XCTAssertEqual(ClaudeCodeScanner.risk(of: .saved).0, .destructive)
        XCTAssertEqual(ClaudeCodeScanner.risk(of: .unreadable).0, .destructive)
    }

    func testScannerBlocksAnIdleWorktreeWithUnsavedWork() async throws {
        let projects = tempDir.appendingPathComponent("Projects")
        let worktree = projects.appendingPathComponent("App/.claude/worktrees/stale-agent")
        try ClaudePurgeFixture.write("code", to: worktree.appendingPathComponent("main.swift"))
        // Old enough to pass the 24 h date check that used to be the only guard.
        try ClaudePurgeFixture.setModificationDate(Date(timeIntervalSinceNow: -3 * 24 * 3_600), of: worktree)

        let scanner = ClaudeCodeScanner(worktreeState: { _ in .uncommittedChanges })
        let items = await scanner.scan(projectRoots: [projects], claudeHome: tempDir.appendingPathComponent("no-claude"))

        let item = try XCTUnwrap(items.first { $0.category == .claudeWorktrees })
        XCTAssertEqual(item.riskTier, .blocked)
        XCTAssertFalse(item.isSelected)
    }
}
