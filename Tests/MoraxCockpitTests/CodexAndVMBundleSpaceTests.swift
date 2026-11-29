import XCTest
import Foundation
@testable import MoraxCockpitKit

/// `~/.codex` (old sessions and worktrees only) and Claude's `vm_bundles`.
final class CodexAndVMBundleSpaceTests: XCTestCase {
    private var home: URL!
    private var codex: URL!
    private var children: [Process] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = try AIDevFixtures.makeRoot("codex_home")
        codex = home.appendingPathComponent(AIDevSpacePaths.codexHome)
    }

    override func tearDownWithError() throws {
        children.forEach(AIDevFixtures.stop)
        try? FileManager.default.removeItem(at: home)
        try super.tearDownWithError()
    }

    private func makeDay(_ relative: String, age: Bool = true) throws -> URL {
        let day = codex.appendingPathComponent("sessions").appendingPathComponent(relative)
        try AIDevFixtures.makeFolder(day, file: "rollout-x.jsonl")
        if age { try AIDevFixtures.age(day) }
        return day
    }

    private func makeWorktree(_ name: String, withRepository: Bool = true) throws -> URL {
        let container = codex.appendingPathComponent("worktrees").appendingPathComponent(name)
        let repository = container.appendingPathComponent("repo")
        try AIDevFixtures.makeFolder(repository)
        if withRepository { try Data("gitdir: x".utf8).write(to: repository.appendingPathComponent(".git")) }
        try AIDevFixtures.age(container)
        return container
    }

    private func scan(usage: ProcessPathUsage? = .nothingInUse, state: WorktreeWorkState = .saved) -> [SpaceSuggestion] {
        CodexSpaceScanner(codexHome: codex, worktreeState: { _ in state }).scan(usage: usage)
    }

    private func paths(_ rows: [SpaceSuggestion]) -> [String] { rows.flatMap(\.urls).map(\.path) }

    func testOldSessionsAreOfferedAsSensitiveAndRecentOnesAreLeft() throws {
        let old = try makeDay("2026/10/01")
        let recent = try makeDay("2026/11/27", age: false)
        let rows = scan().filter { $0.id.hasPrefix("aidev_codex_sessions") }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.riskTier, .destructive)
        XCTAssertTrue(paths(rows).contains(old.path))
        XCTAssertFalse(paths(rows).contains(recent.path))
        XCTAssertTrue(SpaceSuggestionEngine.selecting(rows, tiers: [.safe, .rebuildCost]).allSatisfy { !$0.isSelected })
    }

    func testConfigAuthAndStateFilesAreNeverOffered() throws {
        try makeDay("2026/10/01")
        try makeWorktree("old")
        for file in ["config.toml", "auth.json", "state_5.sqlite", "thread_history_1.sqlite"] {
            try Data(count: 2 * 1024 * 1024).write(to: codex.appendingPathComponent(file))
        }
        try AIDevFixtures.makeFolder(codex.appendingPathComponent("generated_images"))
        try AIDevFixtures.age(codex)
        let offered = paths(scan())
        XCTAssertFalse(offered.isEmpty)
        let allowed = [codex.appendingPathComponent("sessions").path + "/", codex.appendingPathComponent("worktrees").path + "/"]
        XCTAssertTrue(offered.allSatisfy { path in allowed.contains { path.hasPrefix($0) } }, "\(offered)")
    }

    func testSessionHeldOpenByARealProcessIsBlocked() async throws {
        let day = try makeDay("2026/09/01")
        children.append(try AIDevFixtures.spawnSleeper(in: day))
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: day)
        let rows = scan(usage: ProcessPathUsage.current()).filter { $0.urls.map(\.path).contains(day.path) }
        XCTAssertEqual(rows.map(\.riskTier), [.blocked])
    }

    func testWorktreeTiersFollowLotOne() throws {
        let worktree = try makeWorktree("campaign")
        func tier(_ state: WorktreeWorkState) -> RiskTier? {
            scan(state: state).first { $0.urls.map(\.path) == [worktree.path] }?.riskTier
        }
        XCTAssertEqual(tier(.uncommittedChanges), .blocked)
        XCTAssertEqual(tier(.inUse), .blocked)
        XCTAssertEqual(tier(.unpushedCommits(2)), .destructive)
        XCTAssertEqual(tier(.saved), .destructive)
        XCTAssertEqual(tier(.unreadable), .destructive)
    }

    func testWorktreeWithoutRepositoryCountsAsUnverifiedAndRecentOneIsBlocked() throws {
        let bare = try makeWorktree("bare", withRepository: false)
        XCTAssertEqual(scan().first { $0.urls.map(\.path) == [bare.path] }?.riskTier, .destructive)

        let fresh = codex.appendingPathComponent("worktrees/fresh")
        try AIDevFixtures.makeFolder(fresh.appendingPathComponent("repo"))
        XCTAssertEqual(scan().first { $0.urls.map(\.path) == [fresh.path] }?.riskTier, .blocked)
    }

    func testWorktreeARealProcessWorksInIsBlocked() async throws {
        let worktree = try makeWorktree("live")
        let repository = worktree.appendingPathComponent("repo")
        children.append(try AIDevFixtures.spawnSleeper(in: repository))
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: repository)
        let row = scan(usage: ProcessPathUsage.current()).first { $0.urls.map(\.path) == [worktree.path] }
        XCTAssertEqual(row?.riskTier, .blocked)
    }

    func testRevalidatorHoldsCodexFoldersTouchedSinceTheScan() throws {
        let old = try makeWorktree("old")
        let touched = try makeWorktree("touched")
        try Data("new".utf8).write(to: touched.appendingPathComponent("repo/new.txt"))
        let revalidator = AIDevTrashRevalidator(scratchpadRoot: home.appendingPathComponent("tmp"), homeDirectory: home)
        let (kept, held) = revalidator.partition([old, touched], activity: ClaudeSessionActivity(usage: .nothingInUse, liveSessionIDs: []))
        XCTAssertEqual(kept.map(\.path), [old.path])
        XCTAssertEqual(held.map(\.path), [touched.path])
    }

    func testNoCodexFolderGivesNoRow() {
        XCTAssertTrue(scan().isEmpty)
    }

    // MARK: - vm_bundles

    private func makeVMBundles() throws -> URL {
        try AIDevFixtures.makeFolder(home.appendingPathComponent(AIDevSpacePaths.claudeVMBundles).appendingPathComponent("bundle"))
        return home.appendingPathComponent(AIDevSpacePaths.claudeVMBundles)
    }

    private func vmRows(usage: ProcessPathUsage?) -> [SpaceSuggestion] {
        AIDevSpaceScanner(homeDirectory: home, scratchpadRoot: home.appendingPathComponent("tmp")).vmBundleRows(usage: usage)
    }

    func testVMBundlesAreShownSensitiveAndNeverTrashedFromHere() throws {
        try makeVMBundles()
        let row = try XCTUnwrap(vmRows(usage: .nothingInUse).first)
        XCTAssertEqual(row.riskTier, .destructive)
        XCTAssertEqual(row.actionKind, .revealInFinder)
        XCTAssertFalse(row.canTrashDirectly)
        XCTAssertFalse(SpaceSuggestionEngine.selecting([row], tiers: [.safe, .rebuildCost, .destructive])[0].isSelected)
    }

    func testVMBundlesInUseByARealProcessAreBlocked() async throws {
        let bundles = try makeVMBundles()
        let inside = bundles.appendingPathComponent("bundle")
        children.append(try AIDevFixtures.spawnSleeper(in: inside))
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: inside)
        XCTAssertEqual(vmRows(usage: ProcessPathUsage.current()).first?.riskTier, .blocked)
        XCTAssertEqual(vmRows(usage: nil).first?.riskTier, .blocked)
    }

    func testNoVMBundlesGivesNoRow() {
        XCTAssertTrue(vmRows(usage: .nothingInUse).isEmpty)
    }
}
