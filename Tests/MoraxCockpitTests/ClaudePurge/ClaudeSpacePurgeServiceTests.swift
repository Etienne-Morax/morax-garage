import Foundation
import Testing
@testable import MoraxCockpitKit

/// End-to-end purge over a fake home: real git worktrees, real files, fake simulators.
@Suite("ClaudeSpacePurgeService")
struct ClaudeSpacePurgeServiceTests {
    private static let gigabyte: Int64 = 1_000_000_000

    /// Everything a purge can touch, laid out under one temporary directory.
    struct Scenario {
        let root: URL
        let poolArtifact: URL
        let idleArtifact: URL
        let recentArtifact: URL
        let busyArtifact: URL
        let busyWorktree: URL
        let staleVersion: URL
        let currentVersion: URL
        let staleDerivedData: URL
        let freshDerivedData: URL
        let environment: ClaudePurgeEnvironment
        let simulators: RecordingSimulatorControl
    }

    static func makeScenario(in root: URL, failingSimulators: Set<String> = []) throws -> Scenario {
        let now = Date()
        let old = now.addingTimeInterval(-3 * 24 * 3600)
        let repo = root.appendingPathComponent("Projects/app")
        try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "node_modules/\n.next/\n.build/\n")

        let pool = try ClaudePurgeFixture.addClaudeWorktree(named: "pool-aaaaaa", to: repo)
        let idle = try ClaudePurgeFixture.addClaudeWorktree(named: "idle-bbbbbb", to: repo)
        let recent = try ClaudePurgeFixture.addClaudeWorktree(named: "recent-cccccc", to: repo)
        let busy = try ClaudePurgeFixture.addClaudeWorktree(named: "busy-dddddd", to: repo)
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: pool.appendingPathComponent("node_modules/pkg/index.js"))
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: idle.appendingPathComponent(".next/cache/data"))
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: recent.appendingPathComponent("node_modules/pkg/index.js"))
        try ClaudePurgeFixture.writeBlob(byteCount: 64 * 1024, to: busy.appendingPathComponent(".build/debug/app"))
        for worktree in [pool, idle, busy] {
            try ClaudeSpacePurgeServiceTests.ageGitActivity(of: worktree, in: repo, to: old)
        }

        let support = root.appendingPathComponent("Support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let registry = try ClaudePurgeFixture.writeRegistry(in: support, entries: [
            ("pool-aaaaaa", pool.path, nil),
            ("idle-bbbbbb", idle.path, "local_idle"),
            ("recent-cccccc", recent.path, "local_recent"),
            ("busy-dddddd", busy.path, "local_busy")
        ])

        let versions = root.appendingPathComponent("versions")
        let staleVersion = versions.appendingPathComponent("2.1.300")
        let currentVersion = versions.appendingPathComponent("2.1.318")
        try ClaudePurgeFixture.writeBlob(byteCount: 32 * 1024, to: staleVersion)
        try ClaudePurgeFixture.writeBlob(byteCount: 32 * 1024, to: currentVersion)
        try ClaudePurgeFixture.setModificationDate(old, of: staleVersion)
        let launcher = root.appendingPathComponent("bin/claude")
        try FileManager.default.createDirectory(at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: launcher, withDestinationURL: currentVersion)

        let derivedData = root.appendingPathComponent("DerivedData")
        let staleDerivedData = derivedData.appendingPathComponent("App-abc")
        let freshDerivedData = derivedData.appendingPathComponent("Other-def")
        try ClaudePurgeFixture.writeBlob(byteCount: 16 * 1024, to: staleDerivedData.appendingPathComponent("Build/Products/app"))
        try ClaudePurgeFixture.writeBlob(byteCount: 16 * 1024, to: freshDerivedData.appendingPathComponent("Build/Products/app"))
        try ClaudePurgeFixture.age(staleDerivedData, to: old)

        let simulators = RecordingSimulatorControl(devices: [
            SimulatorDevice(udid: "BOOTED", name: "iPhone 18 Pro", isBooted: true, isAvailable: true, dataSizeBytes: 5 * gigabyte),
            SimulatorDevice(udid: "BIG", name: "iPad Pro 13-inch", isBooted: false, isAvailable: true, dataSizeBytes: 4 * gigabyte),
            SimulatorDevice(udid: "TINY", name: "iPhone Air", isBooted: false, isAvailable: true, dataSizeBytes: 20_000_000),
            SimulatorDevice(udid: "GONE", name: "Old iPhone", isBooted: false, isAvailable: false, dataSizeBytes: 1 * gigabyte)
        ], failingUDIDs: failingSimulators)

        var environment = ClaudePurgeEnvironment(
            worktreeLocator: ClaudeWorktreeLocator(registryURL: registry, fallbackProjectRoots: []),
            workingDirectories: FixedWorkingDirectories(paths: [ClaudePurgeFixture.realPath(busy) + "/apps"]),
            simulators: simulators,
            claudeVersions: ClaudeCodeVersionsLocator(versionsDirectory: versions, launcher: launcher),
            derivedDataDirectory: derivedData,
            operationLog: OperationLog(customLogDirectory: root.appendingPathComponent("logs")),
            now: { now }
        )
        environment.minimumFreeableBytes = 0
        return Scenario(
            root: root,
            poolArtifact: pool.appendingPathComponent("node_modules"),
            idleArtifact: idle.appendingPathComponent(".next"),
            recentArtifact: recent.appendingPathComponent("node_modules"),
            busyArtifact: busy.appendingPathComponent(".build"),
            busyWorktree: busy,
            staleVersion: staleVersion,
            currentVersion: currentVersion,
            staleDerivedData: staleDerivedData,
            freshDerivedData: freshDerivedData,
            environment: environment,
            simulators: simulators
        )
    }

    /// Makes git see `worktree` as untouched since `date` (its index, HEAD and folder).
    static func ageGitActivity(of worktree: URL, in repository: URL, to date: Date) throws {
        let gitDirectory = repository.appendingPathComponent(".git/worktrees/\(worktree.lastPathComponent)")
        for name in ["index", "HEAD", "logs/HEAD"] {
            let file = gitDirectory.appendingPathComponent(name)
            if ClaudePurgeFixture.exists(file) {
                try ClaudePurgeFixture.setModificationDate(date, of: file)
            }
        }
        try ClaudePurgeFixture.setModificationDate(date, of: worktree)
    }

    private func targetPaths(_ plan: ClaudePurgePlan, _ category: ClaudePurgeCategory) -> Set<String> {
        Set(plan.targets.filter { $0.category == category }.compactMap { target in
            if case .delete(let url, _) = target.action { return ClaudePurgeFixture.realPath(url) }
            return nil
        })
    }

    @Test("sorts worktree artifacts by activity and skips worktrees in use")
    func sortsWorktreeArtifactsByActivity() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)

            let plan = await ClaudeSpacePurgeService(environment: scenario.environment).makePlan()

            #expect(targetPaths(plan, .idleWorktreeArtifacts) == [
                ClaudePurgeFixture.realPath(scenario.poolArtifact),
                ClaudePurgeFixture.realPath(scenario.idleArtifact)
            ])
            #expect(targetPaths(plan, .recentWorktreeArtifacts) == [ClaudePurgeFixture.realPath(scenario.recentArtifact)])
            #expect(!plan.targets.contains { $0.label.contains("busy-dddddd") })
            #expect(plan.skipped.contains { $0.label.contains("busy-dddddd") })
        }
    }

    @Test("treats a worktree whose Claude conversation moved recently as active")
    func treatsRecentConversationAsActivity() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            let projects = root.appendingPathComponent("claude-projects")
            let idleWorktree = scenario.idleArtifact.deletingLastPathComponent()
            let encoded = ClaudeSpacePurgeService.transcriptFolderName(forWorkingDirectory: idleWorktree.path)
            try ClaudePurgeFixture.write("{}", to: projects.appendingPathComponent("\(encoded)/session.jsonl"))
            var environment = scenario.environment
            environment.claudeProjectsDirectory = projects

            let plan = await ClaudeSpacePurgeService(environment: environment).makePlan()

            #expect(targetPaths(plan, .recentWorktreeArtifacts).contains(ClaudePurgeFixture.realPath(scenario.idleArtifact)))
            #expect(!targetPaths(plan, .idleWorktreeArtifacts).contains(ClaudePurgeFixture.realPath(scenario.idleArtifact)))
        }
    }

    @Test("encodes a working directory the way Claude Code names transcript folders")
    func encodesWorkingDirectoryLikeClaudeCode() {
        let encoded = ClaudeSpacePurgeService.transcriptFolderName(forWorkingDirectory: "/Users/me/Projects/Harness Deepseek/.claude/worktrees/dreamy-hypatia-12a472")

        #expect(encoded == "-Users-me-Projects-Harness-Deepseek--claude-worktrees-dreamy-hypatia-12a472")
    }

    @Test("keeps a Claude Code version a running process executes")
    func keepsClaudeCodeVersionStillExecuted() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            var environment = scenario.environment
            environment.workingDirectories = FixedWorkingDirectories(paths: [], executables: [ClaudePurgeFixture.realPath(scenario.staleVersion)])

            let plan = await ClaudeSpacePurgeService(environment: environment).makePlan()

            #expect(plan.targets(in: .claudeCodeVersions).isEmpty)
        }
    }

    @Test("refuses a plan older than ten minutes")
    func refusesExpiredPlan() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            var past = scenario.environment
            past.now = { Date().addingTimeInterval(-11 * 60) }
            let plan = await ClaudeSpacePurgeService(environment: past).makePlan()

            let result = await ClaudeSpacePurgeService(environment: scenario.environment).execute(plan, categories: plan.defaultSelection)

            #expect(result.removedCount == 0)
            #expect(!result.failures.isEmpty)
            #expect(ClaudePurgeFixture.exists(scenario.poolArtifact))
            #expect(await scenario.simulators.erasedUDIDs.isEmpty)
        }
    }

    @Test("leaves an artifact git stopped ignoring after planning")
    func leavesArtifactNoLongerIgnored() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            let service = ClaudeSpacePurgeService(environment: scenario.environment)
            let plan = await service.makePlan()
            let pool = scenario.poolArtifact.deletingLastPathComponent()
            try ClaudePurgeFixture.write(".next/\n.build/\n", to: pool.appendingPathComponent(".gitignore"))

            let result = await service.execute(plan, categories: [.idleWorktreeArtifacts])

            #expect(ClaudePurgeFixture.exists(scenario.poolArtifact))
            #expect(!ClaudePurgeFixture.exists(scenario.idleArtifact))
            #expect(result.failures.count == 1)
        }
    }

    @Test("leaves DerivedData a build touched after planning")
    func leavesDerivedDataTouchedAfterPlanning() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            let service = ClaudeSpacePurgeService(environment: scenario.environment)
            let plan = await service.makePlan()
            try ClaudePurgeFixture.write("log", to: scenario.staleDerivedData.appendingPathComponent("Logs/Build/now.xcactivitylog"))

            let result = await service.execute(plan, categories: [.derivedData])

            #expect(ClaudePurgeFixture.exists(scenario.staleDerivedData))
            #expect(result.failures.count == 1)
        }
    }

    @Test("leaves out folders whose deletion would free almost nothing")
    func leavesOutFoldersFreeingAlmostNothing() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            var environment = scenario.environment
            environment.minimumFreeableBytes = 1_000_000

            let plan = await ClaudeSpacePurgeService(environment: environment).makePlan()

            #expect(plan.targets(in: .idleWorktreeArtifacts).isEmpty)
            #expect(!plan.targets(in: .simulators).isEmpty)
        }
    }

    @Test("plans simulator erasure only for shutdown simulators holding data")
    func plansSimulatorErasureForShutdownSimulators() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)

            let plan = await ClaudeSpacePurgeService(environment: scenario.environment).makePlan()

            let simulatorActions = plan.targets.filter { $0.category == .simulators }.map(\.action)
            #expect(simulatorActions.contains(.eraseSimulator(udid: "BIG")))
            #expect(simulatorActions.contains(.deleteUnavailableSimulators))
            #expect(!simulatorActions.contains(.eraseSimulator(udid: "BOOTED")))
            #expect(!simulatorActions.contains(.eraseSimulator(udid: "TINY")))
            #expect(plan.skipped.contains { $0.label.contains("iPhone 18 Pro") })
        }
    }

    @Test("selects everything but recently active worktrees by default")
    func selectsEverythingButRecentWorktreesByDefault() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)

            let plan = await ClaudeSpacePurgeService(environment: scenario.environment).makePlan()

            #expect(plan.defaultSelection == [.idleWorktreeArtifacts, .simulators, .claudeCodeVersions, .derivedData])
            #expect(plan.bytes(in: [.simulators]) == 5 * Self.gigabyte)
            #expect(plan.bytes(in: plan.defaultSelection) > plan.bytes(in: [.simulators]))
        }
    }

    @Test("purges the selected categories and leaves everything else in place")
    func purgesSelectedCategoriesOnly() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            let service = ClaudeSpacePurgeService(environment: scenario.environment)
            let plan = await service.makePlan()

            let result = await service.execute(plan, categories: plan.defaultSelection)

            #expect(!ClaudePurgeFixture.exists(scenario.poolArtifact))
            #expect(!ClaudePurgeFixture.exists(scenario.idleArtifact))
            #expect(!ClaudePurgeFixture.exists(scenario.staleVersion))
            #expect(!ClaudePurgeFixture.exists(scenario.staleDerivedData))
            #expect(ClaudePurgeFixture.exists(scenario.recentArtifact))
            #expect(ClaudePurgeFixture.exists(scenario.busyArtifact))
            #expect(ClaudePurgeFixture.exists(scenario.currentVersion))
            #expect(ClaudePurgeFixture.exists(scenario.freshDerivedData))
            #expect(await scenario.simulators.erasedUDIDs == ["BIG"])
            #expect(await scenario.simulators.deleteUnavailableCount == 1)
            #expect(result.failures.isEmpty)
            #expect(result.freedBytes == plan.bytes(in: plan.defaultSelection))
        }
    }

    @Test("reports a failed step and still runs the others")
    func reportsFailedStepAndContinues() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root, failingSimulators: ["BIG"])
            let service = ClaudeSpacePurgeService(environment: scenario.environment)
            let plan = await service.makePlan()

            let result = await service.execute(plan, categories: plan.defaultSelection)

            #expect(result.failures.count == 1)
            #expect(result.failures.first?.label.contains("iPad Pro 13-inch") == true)
            #expect(result.freedBytes == plan.bytes(in: plan.defaultSelection) - 4 * Self.gigabyte)
            #expect(!ClaudePurgeFixture.exists(scenario.poolArtifact))
        }
    }

    @Test("leaves a worktree alone when it came into use after planning")
    func leavesWorktreeThatCameIntoUseAfterPlanning() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let scenario = try Self.makeScenario(in: root)
            let plan = await ClaudeSpacePurgeService(environment: scenario.environment).makePlan()
            var busyNow = scenario.environment
            busyNow.workingDirectories = FixedWorkingDirectories(paths: [ClaudePurgeFixture.realPath(scenario.poolArtifact.deletingLastPathComponent())])

            let result = await ClaudeSpacePurgeService(environment: busyNow).execute(plan, categories: [.idleWorktreeArtifacts])

            #expect(ClaudePurgeFixture.exists(scenario.poolArtifact))
            #expect(!ClaudePurgeFixture.exists(scenario.idleArtifact))
            #expect(result.failures.count == 1)
        }
    }
}
