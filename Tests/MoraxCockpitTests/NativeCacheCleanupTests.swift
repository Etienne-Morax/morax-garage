import XCTest
import Foundation
@testable import MoraxCockpitKit

/// Package manager caches and Docker/Colima are freed by the tools' own commands, through
/// an injected runner: no test runs a real package manager, Docker or Colima.
final class NativeCacheCleanupTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = try AIDevFixtures.makeRoot("native_caches")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    /// A runner where `tools` are installed and report cache folders inside `root`.
    private func runner(_ tools: Set<String>, commandLines: [String]? = [], colimaRunning: Bool = true) throws -> FakeSpaceCommandRunner {
        let pnpm = try AIDevFixtures.makeFolder(root.appendingPathComponent("pnpm-store"))
        let uv = try AIDevFixtures.makeFolder(root.appendingPathComponent("uv-cache"))
        try AIDevFixtures.makeFolder(root.appendingPathComponent("npm/_cacache"))
        let dockerDF = """
        {"Reclaimable":"3.514GB (55%)","Type":"Images"}
        {"Reclaimable":"1.5GB","Type":"Build Cache"}
        """
        return FakeSpaceCommandRunner(
            installed: tools,
            responses: [
                "pnpm store path": SpaceCommandOutput(status: 0, standardOutput: pnpm.path + "\n"),
                "uv cache dir": SpaceCommandOutput(status: 0, standardOutput: uv.path),
                "npm config get cache": SpaceCommandOutput(status: 0, standardOutput: root.appendingPathComponent("npm").path),
                "colima status --json": SpaceCommandOutput(status: colimaRunning ? 0 : 1, standardOutput: ""),
                "docker system df --format {{json .}}": SpaceCommandOutput(status: 0, standardOutput: dockerDF)
            ],
            commandLines: commandLines
        )
    }

    private func row(_ kind: NativeCleanupKind, _ rows: [SpaceSuggestion]) -> SpaceSuggestion? {
        rows.first { $0.actionKind == .nativeCleanup(kind) }
    }

    func testIdleManagersGetRebuildRowsThatNoSelectButtonPicks() throws {
        let rows = NativeCacheScanner(runner: try runner(["pnpm", "uv", "npm"])).scan()
        for kind in [NativeCleanupKind.pnpm, .uv, .npm] {
            let found = try XCTUnwrap(row(kind, rows), "\(kind)")
            XCTAssertEqual(found.riskTier, .rebuildCost)
            XCTAssertFalse(found.canTrashDirectly, "never through the Trash")
        }
        let selected = SpaceSuggestionEngine.selecting(rows, tiers: [.safe, .rebuildCost])
        XCTAssertTrue(selected.allSatisfy { !$0.isSelected })
        XCTAssertTrue(row(.npm, rows)?.urls.first?.path.hasSuffix("npm/_cacache") ?? false)
    }

    func testToolNotInstalledGivesNoRowAndNoCommand() throws {
        let fake = try runner([])
        XCTAssertTrue(NativeCacheScanner(runner: fake).scan().isEmpty)
        XCTAssertTrue(fake.commands.isEmpty)
    }

    func testRunningManagerIsBlockedAndItsCleanupSkipped() throws {
        let lines = [
            "node /opt/homebrew/bin/npx -y some-mcp-server",
            "/Users/someone/.local/bin/uv run server.py",
            "node /opt/homebrew/lib/node_modules/pnpm/bin/pnpm.mjs install"
        ]
        let fake = try runner(["pnpm", "uv", "npm"], commandLines: lines)
        let rows = NativeCacheScanner(runner: fake).scan()
        XCTAssertEqual(row(.npm, rows)?.riskTier, .blocked)
        XCTAssertEqual(row(.uv, rows)?.riskTier, .blocked)
        XCTAssertEqual(row(.pnpm, rows)?.riskTier, .blocked)

        let executor = NativeCleanupExecutor(runner: fake, freeSpace: { 0 })
        for kind in [NativeCleanupKind.pnpm, .uv, .npm] {
            XCTAssertEqual(executor.run(kind).outcome, .skipped(.managerRunning))
        }
        XCTAssertFalse(fake.commands.contains { $0.contains("prune") || $0.contains("clean") })
    }

    func testUnreadableProcessListCountsAsRunning() throws {
        let fake = try runner(["npm"], commandLines: nil)
        XCTAssertEqual(NativeCleanupExecutor(runner: fake, freeSpace: { 0 }).run(.npm).outcome, .skipped(.managerRunning))
    }

    func testArgumentsNamingAManagerDoNotCountAsRunning() {
        XCTAssertFalse(NativeCacheScanner.isRunning(.uv, commandLines: ["/usr/bin/python3 -m tool --name uv"]))
        XCTAssertTrue(NativeCacheScanner.isRunning(.npm, commandLines: ["node /opt/homebrew/lib/node_modules/npm/bin/npm-cli.js ci"]))
    }

    func testExecutorRunsTheNativeCommandsAndReportsTheMeasuredGain() throws {
        let fake = try runner(["pnpm", "uv", "npm"])
        let free = FreeSpaceCounter(start: 1_000)
        fake.onRun = { tool, arguments in
            if arguments.contains("prune") || arguments.contains("clean") { free.add(500) }
        }
        let executor = NativeCleanupExecutor(runner: fake, freeSpace: { free.value })
        let result = executor.run(.npm)
        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.measuredFreedBytes, 500)
        XCTAssertTrue(result.summary.contains("mesuré"))
        XCTAssertTrue(fake.commands.contains(["npm", "cache", "clean", "--force"]))

        XCTAssertEqual(executor.run(.uv).outcome, .completed)
        XCTAssertTrue(fake.commands.contains(["uv", "cache", "prune"]))
        XCTAssertFalse(fake.commands.contains { $0.first == "uv" && $0.contains("--force") }, "uv's own in-use check stays on")
        XCTAssertEqual(executor.run(.pnpm).outcome, .completed)
        XCTAssertTrue(fake.commands.contains(["pnpm", "store", "prune"]))
    }

    func testFailedCommandIsReported() throws {
        let failing = FakeSpaceCommandRunner(
            installed: ["npm"],
            responses: ["npm cache clean --force": SpaceCommandOutput(status: 1, standardOutput: "", standardError: "EPERM")]
        )
        let result = NativeCleanupExecutor(runner: failing, freeSpace: { 0 }).run(.npm)
        guard case .failed(let message) = result.outcome else { return XCTFail("\(result.outcome)") }
        XCTAssertTrue(message.contains("EPERM"))
    }

    // MARK: - Docker / Colima

    func testDockerRowReportsOnlyTheBuildCache() throws {
        let rows = NativeCacheScanner(runner: try runner(["docker", "colima"])).scan()
        let docker = try XCTUnwrap(row(.dockerColima, rows))
        XCTAssertEqual(docker.sizeBytes, 1_500_000_000)
        XCTAssertEqual(docker.riskTier, .rebuildCost)
        XCTAssertTrue(docker.urls.isEmpty, "no VM disk file is ever offered")
    }

    func testDockerCleanupPrunesThenTrimsAndNeverStartsOrStopsTheVM() throws {
        let fake = try runner(["docker", "colima"])
        let result = NativeCleanupExecutor(runner: fake, freeSpace: { 0 }).run(.dockerColima)
        XCTAssertEqual(result.outcome, .completed)
        let actions = fake.commands.filter { $0 != ["colima", "status", "--json"] }
        XCTAssertEqual(actions, [["docker", "builder", "prune", "-f"], ["colima", "ssh", "--", "sudo", "fstrim", "-a"]])
        XCTAssertFalse(fake.commands.contains { $0.contains("start") || $0.contains("stop") })
    }

    func testStoppedColimaGivesNoRowAndSkipsTheCleanup() throws {
        let fake = try runner(["docker", "colima"], colimaRunning: false)
        XCTAssertNil(row(.dockerColima, NativeCacheScanner(runner: fake).scan()))
        XCTAssertEqual(NativeCleanupExecutor(runner: fake, freeSpace: { 0 }).run(.dockerColima).outcome, .skipped(.vmStopped))
        XCTAssertFalse(fake.commands.contains { $0.contains("prune") || $0.contains("fstrim") || $0.contains("start") })
    }

    func testNoDockerOrColimaGivesNoRow() throws {
        XCTAssertNil(row(.dockerColima, NativeCacheScanner(runner: try runner(["docker"])).scan()))
        XCTAssertNil(row(.dockerColima, NativeCacheScanner(runner: try runner(["colima"])).scan()))
    }

    func testDockerSizesUseDecimalUnits() {
        XCTAssertEqual(NativeCacheScanner.parseDockerSize("0B"), 0)
        XCTAssertEqual(NativeCacheScanner.parseDockerSize("917.5kB"), 917_500)
        XCTAssertEqual(NativeCacheScanner.parseDockerSize("3.514GB"), 3_514_000_000)
        XCTAssertNil(NativeCacheScanner.buildCacheReclaimableBytes(#"{"Type":"Images","Reclaimable":"1GB"}"#))
    }

    // MARK: - Totals and the Trash ledger

    func testUpperBoundSizesStayOutOfTheTotals() throws {
        let rows = NativeCacheScanner(runner: try runner(["pnpm", "uv", "npm"])).scan()
        let npm = try XCTUnwrap(row(.npm, rows))
        let summary = SpaceSuggestionEngine.summarize(rows)
        XCTAssertEqual(summary.totalBytes, npm.sizeBytes, "pnpm and uv prune only part of what they show")
        XCTAssertEqual(summary.safeBytes, 0)
    }

    func testNativeCleanupNeverWritesTheTrashLedger() throws {
        let ledgerFile = root.appendingPathComponent("ledger.json")
        let ledger = MoraxTrashLedger(fileURL: ledgerFile)
        let fake = try runner(["npm"])
        _ = NativeCleanupExecutor(runner: fake, freeSpace: { 0 }).run(.npm)
        XCTAssertTrue(ledger.entries().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path))
    }

    // MARK: - Engine

    func testNativeCacheFolderSupersedesTheTrashBasedCacheRows() throws {
        let npmFolder = root.appendingPathComponent("npm/_cacache")
        let nativeRow = try XCTUnwrap(row(.npm, NativeCacheScanner(runner: try runner(["npm"])).scan()))
        let cacheItem = FileItem(
            url: npmFolder, name: "npm cache", sizeBytes: 50 * 1024 * 1024, modifiedDate: Date(),
            category: .devToolCaches, riskTier: .rebuildCost
        )
        let parentItem = FileItem(
            url: root.appendingPathComponent("npm"), name: "npm", sizeBytes: 60 * 1024 * 1024, modifiedDate: Date(),
            category: .devNodeModules, riskTier: .rebuildCost
        )
        let snapshot = CachedScanStore<FileItem>.Snapshot(scanDate: Date(), items: [cacheItem, parentItem])
        let suggestions = SpaceSuggestionEngine().buildSuggestions(
            cleanupSnapshots: [ScannerType.all.id: snapshot],
            storageRoot: nil, aiModels: [], apps: [], extras: [nativeRow]
        )
        XCTAssertFalse(suggestions.contains { $0.source == .cleanupCaches })
        XCTAssertEqual(suggestions.filter { $0.actionKind == .nativeCleanup(.npm) }.count, 1)
    }

    func testHuggingFaceRowsShowTheirLastAccessAndAreNeverBatchSelected() {
        let model = AIModelItem(
            provider: .huggingFace, name: "org/model", paths: [root],
            totalSizeBytes: 2_000_000_000, reclaimableBytes: 2_000_000_000,
            modifiedDate: Date(), lastAccessDate: Date().addingTimeInterval(-10 * 86_400)
        )
        let rows = SpaceSuggestionEngine().buildSuggestions(
            cleanupSnapshots: [:], storageRoot: nil, aiModels: [model], apps: [], extras: []
        )
        let row = try? XCTUnwrap(rows.first)
        XCTAssertEqual(row?.riskTier, .rebuildCost)
        XCTAssertTrue(row?.subtitle.contains("dernier accès connu : il y a 10 jours") ?? false, row?.subtitle ?? "")
        XCTAssertTrue(SpaceSuggestionEngine.selecting(rows, tiers: [.safe]).allSatisfy { !$0.isSelected })
        XCTAssertTrue(SpaceSuggestionEngine.selecting(rows, tiers: [.safe, .rebuildCost]).allSatisfy { !$0.isSelected })
    }
}

private final class FreeSpaceCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64
    init(start: Int64) { bytes = start }
    var value: Int64 { lock.withLock { bytes } }
    func add(_ delta: Int64) { lock.withLock { bytes += delta } }
}
