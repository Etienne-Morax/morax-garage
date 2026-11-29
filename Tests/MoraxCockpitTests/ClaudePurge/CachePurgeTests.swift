import Foundation
import Testing
@testable import MoraxCockpitKit

/// Applications reported as running, matched by bundle identifier prefix.
struct FixedRunningApps: RunningAppChecking {
    let bundleIdentifiers: Set<String>

    func isRunning(bundleIdentifiers wanted: [String], names: [String]) -> Bool {
        wanted.contains { prefix in bundleIdentifiers.contains { $0.lowercased().hasPrefix(prefix.lowercased()) } }
    }
}

/// Device symbols, tool, app and photo caches: found in a fake home, offered only while
/// their app is closed, nothing runs from them and nothing wrote to them lately.
@Suite("Cache purge")
struct CachePurgeTests {
    struct Home {
        let url: URL
        let deviceSupport: URL
        let npmCache: URL
        let npx: URL
        let uvCache: URL
        let oldPlaywright: URL
        let newPlaywright: URL
        let aftershoot: URL
        let swiftPM: URL
        let lightroomPreviews: URL
        let smartPreviews: URL
        let captureOneCache: URL
        let pnpmStore: URL
    }

    static func makeHome(in root: URL, agedTo date: Date = Date().addingTimeInterval(-3 * 24 * 3600)) throws -> Home {
        let home = root.appendingPathComponent("home")
        func blob(_ path: String) throws -> URL {
            let url = home.appendingPathComponent(path)
            try ClaudePurgeFixture.writeBlob(byteCount: 32 * 1024, to: url.appendingPathComponent("data.bin"))
            return url
        }
        let fixture = Home(
            url: home,
            deviceSupport: try blob("Library/Developer/Xcode/iOS DeviceSupport/iPhone17,1 27.0.1 (25A100)"),
            npmCache: try blob(".npm/_cacache"),
            npx: try blob(".npm/_npx/abc123"),
            uvCache: try blob(".cache/uv"),
            oldPlaywright: try blob("Library/Caches/ms-playwright/chromium-1100"),
            newPlaywright: try blob("Library/Caches/ms-playwright/chromium-1200"),
            aftershoot: try blob("Library/Caches/aftershoot"),
            swiftPM: try blob("Library/Caches/org.swift.swiftpm"),
            lightroomPreviews: try blob("Pictures/Lightroom/Lightroom Catalog Previews.lrdata"),
            smartPreviews: try blob("Pictures/Lightroom/Lightroom Catalog Smart Previews.lrdata"),
            captureOneCache: try blob("Pictures/Shoot/Capture/CaptureOne/Cache"),
            pnpmStore: try blob("Library/pnpm/store")
        )
        try ClaudePurgeFixture.write("catalog", to: home.appendingPathComponent("Pictures/Lightroom/Lightroom Catalog.lrcat"))
        try ClaudePurgeFixture.age(home, to: date)
        return fixture
    }

    static func environment(home: URL, root: URL, running: Set<String> = [], executables: Set<String> = []) -> ClaudePurgeEnvironment {
        var environment = ClaudePurgeEnvironment(
            worktreeLocator: ClaudeWorktreeLocator(registryURL: root.appendingPathComponent("no-registry.json"), fallbackProjectRoots: []),
            workingDirectories: FixedWorkingDirectories(paths: [], executables: executables),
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
        environment.cacheLocator = CacheTargetLocator(home: home)
        environment.runningApps = FixedRunningApps(bundleIdentifiers: running)
        return environment
    }

    private func paths(_ plan: ClaudePurgePlan, _ category: ClaudePurgeCategory) -> Set<String> {
        Set(plan.targets(in: category).compactMap { target in
            if case .delete(let url, _) = target.action { return ClaudePurgeFixture.realPath(url) }
            return nil
        })
    }

    @Test("finds rebuildable caches and never the npx folder, the pnpm store or smart previews")
    func locatesOnlyRebuildableCaches() throws {
        try TestFixtures.withTempDirectory { root in
            let home = try Self.makeHome(in: root)

            let found = Set(CacheTargetLocator(home: home.url).candidates().map { ClaudePurgeFixture.realPath($0.url) })

            let expected = [home.deviceSupport, home.npmCache, home.uvCache, home.oldPlaywright, home.aftershoot,
                            home.swiftPM, home.lightroomPreviews, home.captureOneCache]
            #expect(found == Set(expected.map(ClaudePurgeFixture.realPath)))
            #expect(!found.contains(ClaudePurgeFixture.realPath(home.npx)))
            #expect(!found.contains(ClaudePurgeFixture.realPath(home.newPlaywright)))
            #expect(!found.contains(ClaudePurgeFixture.realPath(home.smartPreviews)))
            #expect(!found.contains(ClaudePurgeFixture.realPath(home.pnpmStore)))
        }
    }

    @Test("ignores Lightroom previews without their catalog")
    func ignoresOrphanLightroomPreviews() throws {
        try TestFixtures.withTempDirectory { root in
            let home = try Self.makeHome(in: root)
            try FileManager.default.removeItem(at: home.url.appendingPathComponent("Pictures/Lightroom/Lightroom Catalog.lrcat"))

            let found = CacheTargetLocator(home: home.url).candidates().map { ClaudePurgeFixture.realPath($0.url) }

            #expect(!found.contains(ClaudePurgeFixture.realPath(home.lightroomPreviews)))
        }
    }

    @Test("files caches by category and leaves photo previews opt-in")
    func filesCachesByCategory() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let home = try Self.makeHome(in: root)

            let plan = await ClaudeSpacePurgeService(environment: Self.environment(home: home.url, root: root)).makePlan()

            #expect(paths(plan, .deviceSupport) == [ClaudePurgeFixture.realPath(home.deviceSupport)])
            #expect(paths(plan, .appCaches) == [ClaudePurgeFixture.realPath(home.aftershoot)])
            #expect(paths(plan, .photoPreviews).count == 2)
            #expect(paths(plan, .toolCaches).contains(ClaudePurgeFixture.realPath(home.oldPlaywright)))
            #expect(plan.defaultSelection == [.deviceSupport, .toolCaches, .appCaches])
        }
    }

    @Test("skips caches of open apps, caches a program runs from and caches written lately")
    func skipsCachesInUse() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let home = try Self.makeHome(in: root)
            try ClaudePurgeFixture.write("fresh", to: home.npmCache.appendingPathComponent("index-v5/new"))
            let uvTool = ClaudePurgeFixture.realPath(home.uvCache) + "/archive-v0/tool/bin/python"
            let environment = Self.environment(home: home.url, root: root, running: ["com.apple.dt.Xcode"], executables: [uvTool])

            let plan = await ClaudeSpacePurgeService(environment: environment).makePlan()

            let offered = paths(plan, .toolCaches)
            #expect(!offered.contains(ClaudePurgeFixture.realPath(home.swiftPM)))
            #expect(!offered.contains(ClaudePurgeFixture.realPath(home.uvCache)))
            #expect(!offered.contains(ClaudePurgeFixture.realPath(home.npmCache)))
            #expect(plan.skipped.contains { $0.label == "Cache SwiftPM" && $0.reason.contains("Xcode est ouvert") })
            #expect(plan.skipped.contains { $0.label == "Cache uv" && $0.reason.contains("programme") })
            #expect(plan.skipped.contains { $0.label == "Cache npm" && $0.reason.contains("dans l'heure") })
        }
    }

    @Test("deletes the selected caches and keeps the rest")
    func deletesSelectedCaches() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let home = try Self.makeHome(in: root)
            let service = ClaudeSpacePurgeService(environment: Self.environment(home: home.url, root: root))
            let plan = await service.makePlan()

            let result = await service.execute(plan, categories: plan.defaultSelection)

            #expect(result.failures.isEmpty)
            #expect(!ClaudePurgeFixture.exists(home.deviceSupport))
            #expect(!ClaudePurgeFixture.exists(home.npmCache))
            #expect(!ClaudePurgeFixture.exists(home.oldPlaywright))
            #expect(!ClaudePurgeFixture.exists(home.aftershoot))
            #expect(ClaudePurgeFixture.exists(home.newPlaywright))
            #expect(ClaudePurgeFixture.exists(home.npx))
            #expect(ClaudePurgeFixture.exists(home.lightroomPreviews))
            #expect(ClaudePurgeFixture.exists(home.captureOneCache))
            #expect(ClaudePurgeFixture.exists(home.url.appendingPathComponent("Pictures/Lightroom/Lightroom Catalog.lrcat")))
        }
    }

    @Test("leaves a cache in place when its app opens after planning")
    func leavesCacheWhoseAppOpenedAfterPlanning() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let home = try Self.makeHome(in: root)
            let plan = await ClaudeSpacePurgeService(environment: Self.environment(home: home.url, root: root)).makePlan()
            let nowRunning = Self.environment(home: home.url, root: root, running: ["com.captureone.captureone16"])

            let result = await ClaudeSpacePurgeService(environment: nowRunning).execute(plan, categories: [.photoPreviews])

            #expect(ClaudePurgeFixture.exists(home.captureOneCache))
            #expect(!ClaudePurgeFixture.exists(home.lightroomPreviews))
            #expect(result.failures.count == 1)
            #expect(result.failures.first?.message.contains("Capture One") == true)
        }
    }
}
