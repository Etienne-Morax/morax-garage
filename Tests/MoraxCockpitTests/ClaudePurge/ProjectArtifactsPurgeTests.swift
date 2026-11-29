import Foundation
import Testing
@testable import MoraxCockpitKit

/// The purge offers the ignored build output of the user's own projects, not only of
/// Claude worktrees, with the same in-use and activity rules.
@Suite("Project artifacts purge")
struct ProjectArtifactsPurgeTests {
    struct Scenario {
        let projects: URL
        let idleArtifact: URL
        let recentArtifact: URL
        let busyArtifact: URL
        let archivedBuild: URL
        let worktreeArtifact: URL
        let environment: ClaudePurgeEnvironment
    }

    static func makeScenario(in root: URL) throws -> Scenario {
        let old = Date().addingTimeInterval(-3 * 24 * 3600)
        let projects = root.appendingPathComponent("Projects")
        let ignore = "node_modules/\nbuild/\n.venv/\n.claude/\n"

        let idle = projects.appendingPathComponent("idle-app")
        try ClaudePurgeFixture.makeRepository(at: idle, gitignore: ignore)
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: idle.appendingPathComponent("node_modules/pkg/index.js"))
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: idle.appendingPathComponent("build/Release/App.xcarchive/Info.plist"))
        let worktree = try ClaudePurgeFixture.addClaudeWorktree(named: "wt-aaaaaa", to: idle)
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: worktree.appendingPathComponent("node_modules/pkg/index.js"))

        let recent = projects.appendingPathComponent("Group/recent-app")
        try ClaudePurgeFixture.makeRepository(at: recent, gitignore: ignore)
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: recent.appendingPathComponent(".venv/lib/site.py"))

        let busy = projects.appendingPathComponent("busy-app")
        try ClaudePurgeFixture.makeRepository(at: busy, gitignore: ignore)
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: busy.appendingPathComponent("node_modules/pkg/index.js"))

        for repository in [idle, busy] {
            try ageGitActivity(of: repository, to: old)
        }
        try ClaudeSpacePurgeServiceTests.ageGitActivity(of: worktree, in: idle, to: old)

        let registry = try ClaudePurgeFixture.writeRegistry(in: root, entries: [])
        var environment = ClaudePurgeEnvironment(
            worktreeLocator: ClaudeWorktreeLocator(registryURL: registry, fallbackProjectRoots: [projects]),
            workingDirectories: FixedWorkingDirectories(paths: [ClaudePurgeFixture.realPath(busy) + "/src"]),
            simulators: RecordingSimulatorControl(devices: []),
            claudeVersions: ClaudeCodeVersionsLocator(
                versionsDirectory: root.appendingPathComponent("no-versions"),
                launcher: root.appendingPathComponent("no-launcher")
            ),
            derivedDataDirectory: root.appendingPathComponent("no-derived-data"),
            operationLog: OperationLog(customLogDirectory: root.appendingPathComponent("logs")),
            now: { Date() }
        )
        environment.minimumFreeableBytes = 0
        environment.projectRoots = [projects]
        return Scenario(
            projects: projects,
            idleArtifact: idle.appendingPathComponent("node_modules"),
            recentArtifact: recent.appendingPathComponent(".venv"),
            busyArtifact: busy.appendingPathComponent("node_modules"),
            archivedBuild: idle.appendingPathComponent("build"),
            worktreeArtifact: worktree.appendingPathComponent("node_modules"),
            environment: environment
        )
    }

    /// Makes git see a main checkout as untouched since `date`.
    static func ageGitActivity(of repository: URL, to date: Date) throws {
        for name in ["index", "HEAD", "logs/HEAD"] {
            let file = repository.appendingPathComponent(".git/\(name)")
            if ClaudePurgeFixture.exists(file) {
                try ClaudePurgeFixture.setModificationDate(date, of: file)
            }
        }
        try ClaudePurgeFixture.setModificationDate(date, of: repository)
    }

    private func paths(_ plan: ClaudePurgePlan, _ category: ClaudePurgeCategory) -> Set<String> {
        Set(plan.targets(in: category).compactMap { target in
            if case .delete(let url, _) = target.action { return ClaudePurgeFixture.realPath(url) }
            return nil
        })
    }

    @Test("finds main checkouts and grouped repositories, never inside hidden or artifact folders")
    func locatesProjectRepositories() throws {
        try TestFixtures.withTempDirectory { root in
            let projects = root.appendingPathComponent("Projects")
            try ClaudePurgeFixture.makeRepository(at: projects.appendingPathComponent("app"), gitignore: "")
            try ClaudePurgeFixture.makeRepository(at: projects.appendingPathComponent("Group/tool"), gitignore: "")
            try ClaudePurgeFixture.makeFakeWorktree(named: "copy", in: projects.appendingPathComponent(".stversions"))
            try ClaudePurgeFixture.makeFakeWorktree(named: "vendored", in: projects.appendingPathComponent("loose/node_modules"))

            let found = ProjectRepositoryLocator(roots: [projects]).locate()

            #expect(found.map(\.displayName) == ["Group/tool", "app"])
        }
    }

    @Test("files project artifacts by activity and leaves busy projects alone")
    func filesProjectArtifactsByActivity() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)

            let plan = await ClaudeSpacePurgeService(environment: scenario.environment).makePlan()

            #expect(paths(plan, .idleProjectArtifacts) == [ClaudePurgeFixture.realPath(scenario.idleArtifact)])
            #expect(paths(plan, .recentProjectArtifacts) == [ClaudePurgeFixture.realPath(scenario.recentArtifact)])
            #expect(plan.skipped.contains { $0.label == "busy-app" })
            #expect(!plan.defaultSelection.contains(.recentProjectArtifacts))
            #expect(plan.defaultSelection.contains(.idleProjectArtifacts))
        }
    }

    @Test("lists a Claude worktree inside a project once, as a worktree")
    func listsNestedClaudeWorktreeOnce() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)

            let plan = await ClaudeSpacePurgeService(environment: scenario.environment).makePlan()

            let worktreeArtifact = ClaudePurgeFixture.realPath(scenario.worktreeArtifact)
            #expect(paths(plan, .idleWorktreeArtifacts) == [worktreeArtifact])
            #expect(plan.targets.filter { target in
                if case .delete(let url, _) = target.action { return ClaudePurgeFixture.realPath(url) == worktreeArtifact }
                return false
            }.count == 1)
        }
    }

    @Test("leaves a build folder holding an Xcode archive in place")
    func leavesBuildFolderWithArchive() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)

            let plan = await ClaudeSpacePurgeService(environment: scenario.environment).makePlan()

            #expect(!paths(plan, .idleProjectArtifacts).contains(ClaudePurgeFixture.realPath(scenario.archivedBuild)))
            #expect(plan.skipped.contains { $0.label == "idle-app · build" && $0.reason.contains("archive") })
            #expect(BuildArtifactFinder.holdsReleaseArchive(scenario.archivedBuild))
            #expect(!BuildArtifactFinder.holdsReleaseArchive(scenario.idleArtifact))
        }
    }

    @Test("deletes idle project artifacts and keeps what was not selected")
    func deletesIdleProjectArtifacts() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            let service = ClaudeSpacePurgeService(environment: scenario.environment)
            let plan = await service.makePlan()

            let result = await service.execute(plan, categories: plan.defaultSelection)

            #expect(result.failures.isEmpty)
            #expect(!ClaudePurgeFixture.exists(scenario.idleArtifact))
            #expect(!ClaudePurgeFixture.exists(scenario.worktreeArtifact))
            #expect(ClaudePurgeFixture.exists(scenario.recentArtifact))
            #expect(ClaudePurgeFixture.exists(scenario.busyArtifact))
            #expect(ClaudePurgeFixture.exists(scenario.archivedBuild))
        }
    }

    @Test("leaves a project alone when a process starts working in it after planning")
    func leavesProjectThatCameIntoUse() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            let plan = await ClaudeSpacePurgeService(environment: scenario.environment).makePlan()
            var busyNow = scenario.environment
            busyNow.workingDirectories = FixedWorkingDirectories(paths: [ClaudePurgeFixture.realPath(scenario.idleArtifact.deletingLastPathComponent())])

            let result = await ClaudeSpacePurgeService(environment: busyNow).execute(plan, categories: [.idleProjectArtifacts])

            #expect(ClaudePurgeFixture.exists(scenario.idleArtifact))
            #expect(result.failures.count == 1)
        }
    }
}
