import XCTest
import Foundation
@testable import MoraxCockpitKit

final class SpaceAdvisorTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceAdvisorTests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir, FileManager.default.fileExists(atPath: tempDir.path) {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. SpaceSuggestionEngine Aggregation, Deduplication & Ranking

    func testEngineAggregatesDeduplicatesExcludesBlockedAndRanksByImpact() {
        let now = Date()
        let urlA = tempDir.appendingPathComponent("DerivedData/AppA")
        let urlB = tempDir.appendingPathComponent("DerivedData/AppB")
        let urlBlocked = tempDir.appendingPathComponent("Protected/Secret")
        let urlDestructive = tempDir.appendingPathComponent("Transcripts/Session1.jsonl")

        let itemA1 = FileItem(
            url: urlA,
            sizeBytes: 2_000_000_000,
            modifiedDate: now,
            category: .devXcodeDerivedData,
            riskTier: .safe
        )
        // Duplicate URL across another scanner snapshot — must be counted only once
        let itemA2Duplicate = FileItem(
            url: urlA,
            sizeBytes: 2_000_000_000,
            modifiedDate: now,
            category: .devXcodeDerivedData,
            riskTier: .safe
        )
        let itemB = FileItem(
            url: urlB,
            sizeBytes: 1_000_000_000,
            modifiedDate: now,
            category: .devXcodeDerivedData,
            riskTier: .safe
        )
        let blockedItem = FileItem(
            url: urlBlocked,
            sizeBytes: 10_000_000_000,
            modifiedDate: now,
            category: .claudePreadoptBackups,
            riskTier: .blocked
        )
        let destructiveItem = FileItem(
            url: urlDestructive,
            sizeBytes: 4_000_000_000, // 4 GB * 0.55 = 2.2 vs 3 GB * 1.5 = 4.5
            modifiedDate: now,
            category: .claudeSessionTranscripts,
            riskTier: .destructive
        )

        let snapshots: [String: CachedScanStore<FileItem>.Snapshot] = [
            ScannerType.dev.id: CachedScanStore.Snapshot(scanDate: now, items: [itemA1, itemB]),
            ScannerType.system.id: CachedScanStore.Snapshot(scanDate: now, items: [itemA2Duplicate]),
            ScannerType.claude.id: CachedScanStore.Snapshot(scanDate: now, items: [blockedItem, destructiveItem])
        ]

        let engine = SpaceSuggestionEngine(minCleanupGroupBytes: 100)
        let suggestions = engine.buildSuggestions(
            cleanupSnapshots: snapshots,
            storageRoot: nil,
            aiModels: [],
            apps: [],
            extras: [],
            now: now
        )

        XCTAssertEqual(suggestions.count, 2, "Blocked items must be excluded and duplicates merged")
        XCTAssertEqual(suggestions[0].title, CleanupCategory.devXcodeDerivedData.rawValue)
        XCTAssertEqual(suggestions[0].sizeBytes, 3_000_000_000)
        XCTAssertEqual(suggestions[0].itemCount, 2)
        XCTAssertEqual(suggestions[0].riskTier, .safe)
        XCTAssertFalse(suggestions[0].isSelected, "Suggestions must default to unselected")

        XCTAssertEqual(suggestions[1].title, CleanupCategory.claudeSessionTranscripts.rawValue)
        XCTAssertEqual(suggestions[1].sizeBytes, 4_000_000_000)
        XCTAssertEqual(suggestions[1].riskTier, .destructive)

        let summary = SpaceSuggestionEngine.summarize(suggestions)
        XCTAssertEqual(summary.totalBytes, 7_000_000_000)
        XCTAssertEqual(summary.safeBytes, 3_000_000_000)
        XCTAssertEqual(summary.destructiveBytes, 4_000_000_000)
        XCTAssertEqual(summary.rebuildBytes, 0)
    }

    // MARK: - 2. Large & Old Files Extraction from StorageNode

    func testEngineExtractsLargeOldFilesAndSkipsSyntheticAndCoveredNodes() {
        let now = Date()
        let oldDate = Calendar.current.date(byAdding: .day, value: -180, to: now)!
        let recentDate = Calendar.current.date(byAdding: .day, value: -5, to: now)!

        let rootURL = tempDir.appendingPathComponent("HomeRoot")
        let oldMovieURL = rootURL.appendingPathComponent("Videos/OldRender.mov")
        let recentIsoURL = rootURL.appendingPathComponent("Downloads/macOS.iso")
        let coveredByCleanupURL = rootURL.appendingPathComponent("Downloads/CoveredInstaller.dmg")
        let aggregateURL = rootURL.appendingPathComponent("Misc")
        let cloudURL = rootURL.appendingPathComponent("iCloudStub.mov")
        let symlinkURL = rootURL.appendingPathComponent("LinkToMovie.mov")

        let oldMovieNode = StorageNode(
            url: oldMovieURL,
            name: "OldRender.mov",
            logicalSizeBytes: 800_000_000,
            allocatedSizeBytes: 800_000_000,
            isDirectory: false,
            modifiedDate: oldDate
        )
        let recentIsoNode = StorageNode(
            url: recentIsoURL,
            name: "macOS.iso",
            logicalSizeBytes: 2_000_000_000,
            allocatedSizeBytes: 2_000_000_000,
            isDirectory: false,
            modifiedDate: recentDate
        )
        let coveredNode = StorageNode(
            url: coveredByCleanupURL,
            name: "CoveredInstaller.dmg",
            logicalSizeBytes: 900_000_000,
            allocatedSizeBytes: 900_000_000,
            isDirectory: false,
            modifiedDate: oldDate
        )
        let aggregateNode = StorageNode(
            url: aggregateURL,
            name: "50 éléments plus petits",
            logicalSizeBytes: 500_000_000,
            allocatedSizeBytes: 500_000_000,
            itemCount: 50,
            isDirectory: false,
            isAggregate: true,
            modifiedDate: oldDate
        )
        let cloudNode = StorageNode(
            url: cloudURL,
            name: "iCloudStub.mov",
            logicalSizeBytes: 5_000_000_000,
            allocatedSizeBytes: 0,
            isDirectory: false,
            isCloudPlaceholder: true,
            modifiedDate: oldDate
        )
        let symlinkNode = StorageNode(
            url: symlinkURL,
            name: "LinkToMovie.mov",
            logicalSizeBytes: 1_500_000_000,
            allocatedSizeBytes: 1_500_000_000,
            isDirectory: false,
            isSymlink: true,
            modifiedDate: oldDate
        )

        let rootNode = StorageNode(
            url: rootURL,
            name: "HomeRoot",
            isDirectory: true,
            children: [oldMovieNode, recentIsoNode, coveredNode, aggregateNode, cloudNode, symlinkNode]
        )

        let cleanupCoveredItem = FileItem(
            url: coveredByCleanupURL,
            sizeBytes: 900_000_000,
            modifiedDate: oldDate,
            category: .installerDMG,
            riskTier: .rebuildCost
        )

        let engine = SpaceSuggestionEngine(
            minCleanupGroupBytes: 100,
            minLargeFileBytes: 100_000_000,
            staleDays: 90
        )

        let suggestions = engine.buildSuggestions(
            cleanupSnapshots: [
                ScannerType.installers.id: CachedScanStore.Snapshot(scanDate: now, items: [cleanupCoveredItem])
            ],
            storageRoot: rootNode,
            aiModels: [],
            apps: [],
            extras: [],
            now: now
        )

        let largeSuggestions = suggestions.filter { $0.source == .largeOldFiles }
        XCTAssertEqual(largeSuggestions.count, 2, "Only OldRender.mov and macOS.iso should appear")

        let titles = Set(largeSuggestions.map(\.title))
        XCTAssertTrue(titles.contains("OldRender.mov"))
        XCTAssertTrue(titles.contains("macOS.iso"))
        XCTAssertFalse(titles.contains("CoveredInstaller.dmg"))
        XCTAssertFalse(titles.contains("50 éléments plus petits"))
        XCTAssertFalse(titles.contains("iCloudStub.mov"))
        XCTAssertFalse(titles.contains("LinkToMovie.mov"))

        // No quarantine flag: macOS never saw it arrive, so nothing proves it can be re-downloaded.
        let isoSuggestion = largeSuggestions.first { $0.title == "macOS.iso" }
        XCTAssertEqual(isoSuggestion?.riskTier, .destructive)

        let movieSuggestion = largeSuggestions.first { $0.title == "OldRender.mov" }
        XCTAssertEqual(movieSuggestion?.riskTier, .destructive)
        XCTAssertTrue(movieSuggestion?.subtitle.contains("6 mois") == true)
    }

    // MARK: - 3. AI Models & Heavy / Unused Applications

    func testEngineBuildsAIModelsAndAppsSuggestions() {
        let now = Date()
        let sixMonthsAgo = Calendar.current.date(byAdding: .day, value: -180, to: now)!
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!

        let largeModel = AIModelItem(
            provider: .ollama,
            name: "qwen3:32b",
            paths: [tempDir.appendingPathComponent("ollama/qwen3")],
            totalSizeBytes: 20_000_000_000,
            reclaimableBytes: 18_000_000_000,
            modifiedDate: sixMonthsAgo
        )
        let smallModel = AIModelItem(
            provider: .huggingFace,
            name: "tiny-embed",
            paths: [tempDir.appendingPathComponent("hf/tiny")],
            totalSizeBytes: 100_000_000,
            reclaimableBytes: 100_000_000,
            modifiedDate: yesterday
        )

        let systemApp = AppInventoryItem(
            name: "Safari",
            bundleURL: URL(fileURLWithPath: "/System/Applications/Safari.app"),
            bundleIdentifier: "com.apple.Safari",
            version: "18.0",
            sizeBytes: 2_000_000_000,
            lastUsedDate: sixMonthsAgo
        )
        let oldUserApp = AppInventoryItem(
            name: "OldEditor",
            bundleURL: URL(fileURLWithPath: "/Applications/OldEditor.app"),
            bundleIdentifier: "com.example.oldeditor",
            version: "1.0",
            sizeBytes: 600_000_000,
            lastUsedDate: sixMonthsAgo
        )
        let recentSmallApp = AppInventoryItem(
            name: "RecentTool",
            bundleURL: URL(fileURLWithPath: "/Applications/RecentTool.app"),
            bundleIdentifier: "com.example.recenttool",
            version: "2.0",
            sizeBytes: 300_000_000,
            lastUsedDate: yesterday
        )
        let recentHugeApp = AppInventoryItem(
            name: "Xcode",
            bundleURL: URL(fileURLWithPath: "/Applications/Xcode.app"),
            bundleIdentifier: "com.apple.dt.Xcode",
            version: "16.0",
            sizeBytes: 12_000_000_000,
            lastUsedDate: yesterday
        )

        let engine = SpaceSuggestionEngine(
            staleDays: 90,
            minAIModelBytes: 500_000_000,
            minAppBytes: 250_000_000
        )

        let suggestions = engine.buildSuggestions(
            cleanupSnapshots: [:],
            storageRoot: nil,
            aiModels: [largeModel, smallModel],
            apps: [systemApp, oldUserApp, recentSmallApp, recentHugeApp],
            extras: [],
            now: now
        )

        let aiSuggestions = suggestions.filter { $0.source == .aiModels }
        XCTAssertEqual(aiSuggestions.count, 1)
        XCTAssertEqual(aiSuggestions[0].sizeBytes, 18_000_000_000, "Must use reclaimableBytes excluding shared layers")
        XCTAssertEqual(aiSuggestions[0].actionKind, .openInTab(tabID: "aiModels"))

        let appSuggestions = suggestions.filter { $0.source == .unusedApps }
        let appTitles = Set(appSuggestions.map(\.title))
        XCTAssertTrue(appTitles.contains("Application : OldEditor"))
        XCTAssertTrue(appTitles.contains("Application : Xcode"))
        XCTAssertFalse(appTitles.contains("Application : Safari"), "System apps must never be suggested")
        XCTAssertFalse(appTitles.contains("Application : RecentTool"), "Recent <1GB apps should not be suggested")
    }

    // MARK: - 4. SystemExtrasScanner Fixture Test

    func testSystemExtrasScannerDetectsTargetsAndRespectsOrphanAllowlist() throws {
        let fm = FileManager.default
        let payload = Data(repeating: 0xAB, count: 4_096)

        // Create iOS Backup
        let backupDir = tempDir.appendingPathComponent("Library/Application Support/MobileSync/Backup/device1")
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        try payload.write(to: backupDir.appendingPathComponent("Manifest.db"))

        // Create Xcode CoreSimulator Caches
        let simCacheDir = tempDir.appendingPathComponent("Library/Developer/CoreSimulator/Caches/dyld")
        try fm.createDirectory(at: simCacheDir, withIntermediateDirectories: true)
        try payload.write(to: simCacheDir.appendingPathComponent("cache.bin"))

        // Create Docker.raw
        let dockerFile = tempDir.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        try fm.createDirectory(at: dockerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: dockerFile)

        // Create Trash file
        let trashDir = tempDir.appendingPathComponent(".Trash")
        try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        try payload.write(to: trashDir.appendingPathComponent("old.zip"))

        // Create Application Support folders: installed app, Apple allowlisted, and orphaned app
        let appSupportDir = tempDir.appendingPathComponent("Library/Application Support")
        let installedDataDir = appSupportDir.appendingPathComponent("Slack")
        let appleAllowedDir = appSupportDir.appendingPathComponent("com.apple.spotlight")
        let genericAllowedDir = appSupportDir.appendingPathComponent("Adobe")
        let orphanDir = appSupportDir.appendingPathComponent("ForgottenAppPro")

        for dir in [installedDataDir, appleAllowedDir, genericAllowedDir, orphanDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try payload.write(to: dir.appendingPathComponent("data.bin"))
        }

        let installedApps = [
            AppInventoryItem(
                name: "Slack",
                bundleURL: URL(fileURLWithPath: "/Applications/Slack.app"),
                bundleIdentifier: "com.tinyspeck.slackmacgap",
                version: "4.0",
                sizeBytes: 500_000_000,
                lastUsedDate: Date()
            )
        ]

        let scanner = SystemExtrasScanner(homeDirectory: tempDir)
        let results = scanner.scan(installedApps: installedApps, minimumBytes: 1_024)
        let ids = Set(results.map(\.id))

        XCTAssertTrue(ids.contains("extras_ios_backups"))
        XCTAssertTrue(ids.contains("extras_xcode_sim_caches"))
        XCTAssertTrue(ids.contains("extras_docker_raw"))
        XCTAssertTrue(ids.contains("extras_macos_trash"))
        XCTAssertTrue(ids.contains("extras_orphan_Application Support_forgottenapppro"))

        XCTAssertFalse(ids.contains("extras_orphan_Application Support_slack"))
        XCTAssertFalse(ids.contains("extras_orphan_Application Support_com.apple.spotlight"))
        XCTAssertFalse(ids.contains("extras_orphan_Application Support_adobe"))

        let simSuggestion = results.first { $0.id == "extras_xcode_sim_caches" }
        XCTAssertEqual(simSuggestion?.riskTier, .safe)
        XCTAssertEqual(simSuggestion?.actionKind, .trashURLs)

        let backupSuggestion = results.first { $0.id == "extras_ios_backups" }
        XCTAssertEqual(backupSuggestion?.riskTier, .destructive)
        XCTAssertEqual(backupSuggestion?.actionKind, .revealInFinder)
    }

    func testOrphanScanSkipsFoldersOwnedByCommandLineToolsAndNeverRatesOrphansRebuildable() throws {
        let fm = FileManager.default
        let payload = Data(repeating: 0xAB, count: 4_096)
        let appSupportDir = tempDir.appendingPathComponent("Library/Application Support")
        // Syncthing installed by Homebrew has no .app: its live config must never look orphaned.
        for name in ["Syncthing", "ForgottenAppPro"] {
            let dir = appSupportDir.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try payload.write(to: dir.appendingPathComponent("data.bin"))
        }
        let trashDir = tempDir.appendingPathComponent(".Trash")
        try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        try payload.write(to: trashDir.appendingPathComponent("Syncthing.db"))
        let slack = AppInventoryItem(
            name: "Slack",
            bundleURL: URL(fileURLWithPath: "/Applications/Slack.app"),
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            version: "4.0",
            sizeBytes: 500_000_000,
            lastUsedDate: Date()
        )

        let results = SystemExtrasScanner(homeDirectory: tempDir).scan(
            installedApps: [slack],
            minimumBytes: 1_024,
            tools: CommandLineToolInventory(names: ["syncthing"])
        )

        XCTAssertNil(results.first { $0.title.contains("Syncthing") }, "A Homebrew tool's data is not orphaned")
        let orphan = try XCTUnwrap(results.first { $0.id == "extras_orphan_Application Support_forgottenapppro" })
        XCTAssertEqual(orphan.riskTier, .destructive, "Orphan guesses are never selected with the rebuildable items")
        // Emptying the Trash deletes for good whatever Morax moved there: never rated safe.
        XCTAssertEqual(results.first { $0.id == "extras_macos_trash" }?.riskTier, .destructive)
    }

    func testCommandLineToolInventoryReadsHomebrewAndLaunchAgentNames() throws {
        let fm = FileManager.default
        let cellar = tempDir.appendingPathComponent("homebrew/Cellar")
        try fm.createDirectory(at: cellar.appendingPathComponent("syncthing/2.1.3"), withIntermediateDirectories: true)
        let agents = tempDir.appendingPathComponent("LaunchAgents")
        try fm.createDirectory(at: agents, withIntermediateDirectories: true)
        try Data().write(to: agents.appendingPathComponent("com.example.backupd.plist"))

        let inventory = CommandLineToolInventory.scan(
            packageDirectories: [cellar],
            launchAgentDirectories: [agents],
            executablePaths: ["/opt/homebrew/bin/ollama"]
        )

        XCTAssertTrue(inventory.owns(folderName: "Syncthing"))
        XCTAssertTrue(inventory.owns(folderName: "backupd"))
        XCTAssertTrue(inventory.owns(folderName: "Ollama"))
        XCTAssertFalse(inventory.owns(folderName: "ForgottenAppPro"))
        XCTAssertFalse(inventory.owns(folderName: "com"), "Domain segments are not tool names")
    }

    private func suggestion(
        _ id: String,
        tier: RiskTier,
        action: SpaceSuggestionActionKind = .trashURLs,
        size: Int64 = 1_000
    ) -> SpaceSuggestion {
        SpaceSuggestion(
            id: id, title: id, subtitle: id, source: .systemExtras, sizeBytes: size, itemCount: 1,
            riskTier: tier, riskReason: "", urls: [tempDir.appendingPathComponent(id)], actionKind: action
        )
    }

    func testSelectButtonsOnlyCountAndPickRowsTheAppCanTrash() {
        // 27/11: the « Sûr » total was the reveal-only Trash row, so select-all picked nothing.
        let rows = [
            suggestion("extras_macos_trash", tier: .safe, action: .revealInFinder, size: 32_000),
            suggestion("cache", tier: .safe, size: 3_000),
            suggestion("node_modules", tier: .rebuildCost, size: 20_000),
            suggestion("xcode_app", tier: .rebuildCost, action: .openInTab(tabID: "apps"), size: 4_000),
            suggestion("backup_bundle", tier: .destructive, size: 2_000)
        ]

        let summary = SpaceSuggestionEngine.summarize(rows)
        XCTAssertEqual(summary.selectableSafeBytes, 3_000)
        XCTAssertEqual(summary.selectableRebuildBytes, 20_000)

        let safe = SpaceSuggestionEngine.selecting(rows, tiers: [.safe]).filter(\.isSelected).map(\.id)
        XCTAssertEqual(safe, ["cache"])
        let wide = SpaceSuggestionEngine.selecting(rows, tiers: [.safe, .rebuildCost]).filter(\.isSelected).map(\.id)
        XCTAssertEqual(wide, ["cache", "node_modules"])
    }

    func testCachedOrphanAndTrashRowsAreReclassifiedSensitive() {
        let cached = [
            suggestion("extras_orphan_Application Support_syncthing", tier: .rebuildCost),
            suggestion("extras_macos_trash", tier: .safe, action: .revealInFinder),
            suggestion("extras_xcode_sim_caches", tier: .safe)
        ]

        let tiers = SystemExtrasScanner.reclassifyCachedSuggestions(cached).map(\.riskTier)

        XCTAssertEqual(tiers, [.destructive, .destructive, .safe])
    }

    // MARK: - 5. Cross-Tab Sync: CleanupStateService & CacheTelemetryService

    @MainActor
    func testCleanupStateServiceScanAllAndRemoveTrashedURLs() async throws {
        let cacheDir = tempDir.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let devURL = tempDir.appendingPathComponent("proj/DerivedData")
        let browserURL = tempDir.appendingPathComponent("Caches/Safari/Cache.db")
        let now = Date()

        let cleanupService = CleanupStateService(
            customCacheDirectory: cacheDir,
            scanRunner: { scanner, _ in
                switch scanner {
                case .dev:
                    return [FileItem(url: devURL, sizeBytes: 500_000, modifiedDate: now, category: .devXcodeDerivedData, riskTier: .safe)]
                case .browsers:
                    return [FileItem(url: browserURL, sizeBytes: 300_000, modifiedDate: now, category: .browserSafariCache, riskTier: .safe)]
                default:
                    return []
                }
            }
        )

        let snapshots = await cleanupService.scanAllConcreteScanners()
        XCTAssertEqual(snapshots[ScannerType.dev.id]?.items.count, 1)
        XCTAssertEqual(snapshots[ScannerType.browsers.id]?.items.count, 1)
        XCTAssertEqual(snapshots[ScannerType.all.id]?.items.count, 2)

        cleanupService.removeTrashedURLs([devURL])
        XCTAssertEqual(cleanupService.cachedSnapshots[ScannerType.dev.id]?.items.count, 0)
        XCTAssertEqual(cleanupService.cachedSnapshots[ScannerType.all.id]?.items.count, 1)
        XCTAssertEqual(cleanupService.cachedSnapshots[ScannerType.browsers.id]?.items.count, 1)
    }

    func testCacheTelemetryBuildSnapshotMatchesCleanupItems() {
        let now = Date()
        let resolveItem = FileItem(
            url: tempDir.appendingPathComponent("CacheClip/1"),
            sizeBytes: 1_000_000,
            modifiedDate: now,
            category: .resolveRenderCache,
            riskTier: .safe
        )
        let safariItem = FileItem(
            url: tempDir.appendingPathComponent("Safari/Cache.db"),
            sizeBytes: 2_500_000,
            modifiedDate: now,
            category: .browserSafariCache,
            riskTier: .safe
        )
        let lrItem = FileItem(
            url: tempDir.appendingPathComponent("Lightroom.lrdata"),
            sizeBytes: 4_000_000,
            modifiedDate: now,
            category: .lightroomPreviews,
            riskTier: .rebuildCost
        )

        let snapshot = CacheTelemetryService.buildSnapshot(
            resolveItems: [resolveItem],
            photoItems: [lrItem],
            claudeItems: [],
            browserItems: [safariItem],
            systemItems: [],
            timestamp: now,
            extraCloudDirs: []
        )

        XCTAssertEqual(snapshot.resolveSizeBytes, 1_000_000)
        XCTAssertEqual(snapshot.lightroomSizeBytes, 4_000_000)
        XCTAssertEqual(snapshot.browsersSizeBytes, 2_500_000)
        XCTAssertEqual(snapshot.browserBreakdown["Safari"], 2_500_000)
        XCTAssertEqual(snapshot.grandTotal, 7_500_000)
    }

    // MARK: - 6. SHA-256 Duplicate File Scanner

    func testDuplicateFileScannerFindsExactDuplicatesAndKeepsOneCopy() throws {
        let fm = FileManager.default
        let folderA = tempDir.appendingPathComponent("Archive")
        let folderB = tempDir.appendingPathComponent("Copies")
        try fm.createDirectory(at: folderA, withIntermediateDirectories: true)
        try fm.createDirectory(at: folderB, withIntermediateDirectories: true)

        let byteCount = 200_000 // > 128 KB to exercise partial head+tail + full SHA-256 tiers
        let sharedPayload = Data((0..<byteCount).map { UInt8($0 % 251) })
        var differentMidPayload = sharedPayload
        differentMidPayload[byteCount / 2] ^= 0xFF // Same size, same head/tail, different middle!

        let originalURL = folderA.appendingPathComponent("dataset.bin")
        let duplicateURL = folderB.appendingPathComponent("dataset-copy.bin")
        let sameSizeDifferentURL = folderB.appendingPathComponent("different-mid.bin")
        let hardlinkURL = folderB.appendingPathComponent("dataset-hardlink.bin")

        try sharedPayload.write(to: originalURL)
        try sharedPayload.write(to: duplicateURL)
        try differentMidPayload.write(to: sameSizeDifferentURL)
        try fm.linkItem(at: originalURL, to: hardlinkURL)

        // Ensure originalURL has an older modification date so deterministic keep-one picks it
        let olderDate = Date().addingTimeInterval(-3600)
        try fm.setAttributes([.modificationDate: olderDate], ofItemAtPath: originalURL.path)

        let scanner = DuplicateFileScanner(minFileBytes: 100_000)
        let results = scanner.scan(directories: [folderA, folderB])

        XCTAssertEqual(results.count, 1, "Only true byte-identical distinct-inode duplicates should be returned")
        let suggestion = results[0]
        XCTAssertEqual(suggestion.source, .duplicates)
        XCTAssertEqual(suggestion.itemCount, 1, "One original copy must remain untouched")
        XCTAssertEqual(suggestion.urls.map(\.standardizedFileURL), [duplicateURL.standardizedFileURL])
        XCTAssertFalse(suggestion.urls.contains(originalURL.standardizedFileURL))
        XCTAssertFalse(suggestion.urls.contains(hardlinkURL.standardizedFileURL))
        XCTAssertFalse(suggestion.urls.contains(sameSizeDifferentURL.standardizedFileURL))
        XCTAssertGreaterThanOrEqual(suggestion.sizeBytes, Int64(byteCount))

        // Verify SpaceSuggestionEngine includes .duplicates and excludes duplicate copy from largeOldFiles
        let now = Date()
        let nodeOrig = StorageNode(
            url: originalURL,
            name: originalURL.lastPathComponent,
            logicalSizeBytes: Int64(byteCount),
            allocatedSizeBytes: Int64(byteCount),
            isDirectory: false,
            modifiedDate: olderDate
        )
        let nodeDup = StorageNode(
            url: duplicateURL,
            name: duplicateURL.lastPathComponent,
            logicalSizeBytes: Int64(byteCount),
            allocatedSizeBytes: Int64(byteCount),
            isDirectory: false,
            modifiedDate: now
        )
        let rootNode = StorageNode(
            url: tempDir,
            name: "Root",
            isDirectory: true,
            children: [nodeOrig, nodeDup]
        )

        let engine = SpaceSuggestionEngine(minLargeFileBytes: 100_000)
        let combined = engine.buildSuggestions(
            cleanupSnapshots: [:],
            storageRoot: rootNode,
            aiModels: [],
            apps: [],
            extras: [],
            duplicates: results,
            now: now
        )

        let dupSuggestions = combined.filter { $0.source == .duplicates }
        let largeSuggestions = combined.filter { $0.source == .largeOldFiles }
        XCTAssertEqual(dupSuggestions.count, 1)
        XCTAssertFalse(
            largeSuggestions.contains { $0.urls.contains(duplicateURL.standardizedFileURL) },
            "Duplicate URL already covered by .duplicates must not be double-counted in .largeOldFiles"
        )
        // Duplicates are reviewed one by one: they count as destructive, never as rebuildable.
        let summary = SpaceSuggestionEngine.summarize(combined)
        XCTAssertGreaterThan(summary.destructiveBytes, 0)
    }

    // MARK: - 7. Log Self-Protection & Batch Cap Logging

    func testSystemCacheScannerSkipsMoraxGarageOwnLogs() async throws {
        let fm = FileManager.default
        let cachesDir = tempDir.appendingPathComponent("Caches")
        let logsDir = tempDir.appendingPathComponent("Logs")
        let moraxLogs = logsDir.appendingPathComponent("MoraxGarage")
        let otherLogs = logsDir.appendingPathComponent("OtherApp")

        try fm.createDirectory(at: cachesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: moraxLogs, withIntermediateDirectories: true)
        try fm.createDirectory(at: otherLogs, withIntermediateDirectories: true)

        try "self log".write(to: moraxLogs.appendingPathComponent("operations.log"), atomically: true, encoding: .utf8)
        try "other log".write(to: otherLogs.appendingPathComponent("app.log"), atomically: true, encoding: .utf8)

        let items = await SystemCacheScanner().scan(
            customCachesDirectory: cachesDir,
            customLogsDirectory: logsDir
        )

        let names = Set(items.map(\.name))
        XCTAssertTrue(names.contains("OtherApp"))
        XCTAssertFalse(names.contains("MoraxGarage"), "MoraxGarage must never offer its own operations.log folder for deletion")
    }

    func testTrashBatchLogsBlockedBatchLimitError() async throws {
        let logDir = tempDir.appendingPathComponent("OpLog")
        let opLog = OperationLog(customLogDirectory: logDir)
        let service = TrashService(operationLog: opLog, fileTrasher: { _ in nil })

        let dummyRequests = (0..<(SafetyGate.maxItemCap + 1)).map { index in
            TrashRequest(
                url: tempDir.appendingPathComponent("file_\(index).tmp"),
                scanRoot: tempDir
            )
        }

        do {
            _ = try await service.trashBatch(requests: dummyRequests)
            XCTFail("Expected itemCapExceeded error to be thrown")
        } catch let error as SafetyGateError {
            if case .itemCapExceeded = error {
                // Expected
            } else {
                XCTFail("Unexpected SafetyGateError: \(error)")
            }
        }

        let entries = opLog.readEntries(errorsOnly: true)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].action.uppercased(), "TRASH")
        XCTAssertEqual(entries[0].outcome.uppercased(), "BLOCKED")
        XCTAssertTrue(entries[0].isError)
    }
}
