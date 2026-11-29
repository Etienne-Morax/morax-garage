import XCTest
import Foundation
@testable import MoraxCockpitKit

/// Scratchpads of live Claude sessions must never be offered: dozens run on this Mac.
final class ClaudeScratchpadScannerTests: XCTestCase {
    private var root: URL!
    private var children: [Process] = []
    private let projectName = "-Users-someone-Projects-demo"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = try AIDevFixtures.makeRoot("scratchpads")
    }

    override func tearDownWithError() throws {
        children.forEach(AIDevFixtures.stop)
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func makeSession(_ id: String = UUID().uuidString.lowercased(), age: Bool = true) throws -> URL {
        let session = root.appendingPathComponent(projectName).appendingPathComponent(id)
        try AIDevFixtures.makeFolder(session.appendingPathComponent("scratchpad"))
        if age { try AIDevFixtures.age(session) }
        return session
    }

    private func scan(usage: ProcessPathUsage? = .nothingInUse, live: Set<String>? = []) -> [SpaceSuggestion] {
        ClaudeScratchpadScanner(root: root).scan(activity: ClaudeSessionActivity(usage: usage, liveSessionIDs: live))
    }

    private func row(containing session: URL, in rows: [SpaceSuggestion]) -> SpaceSuggestion? {
        rows.first { $0.urls.map(\.path).contains(session.path) }
    }

    func testFinishedQuietSessionIsOfferedAsSafe() throws {
        let session = try makeSession()
        let row = try XCTUnwrap(row(containing: session, in: scan()))
        XCTAssertEqual(row.riskTier, .safe)
        XCTAssertEqual(row.actionKind, .trashURLs)
        XCTAssertEqual(row.source, .aiDev)
        XCTAssertTrue(row.canTrashDirectly)
    }

    func testRegisteredLiveSessionIsBlocked() throws {
        let id = UUID().uuidString.lowercased()
        let session = try makeSession(id)
        let row = try XCTUnwrap(row(containing: session, in: scan(live: [id])))
        XCTAssertEqual(row.riskTier, .blocked)
        XCTAssertFalse(row.canTrashDirectly)
    }

    func testRealProcessWorkingInsideScratchpadBlocksIt() async throws {
        let session = try makeSession()
        let scratchpad = session.appendingPathComponent("scratchpad")
        children.append(try AIDevFixtures.spawnSleeper(in: scratchpad))
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: scratchpad)

        let usage = try XCTUnwrap(ProcessPathUsage.current())
        let hold = ClaudeScratchpadScanner.hold(session: session, activity: ClaudeSessionActivity(usage: usage, liveSessionIDs: []), now: Date())
        XCTAssertEqual(hold, .inUse)
        XCTAssertEqual(row(containing: session, in: scan(usage: usage))?.riskTier, .blocked)
    }

    func testProcessWorkingInTheProjectBlocksItsScratchpads() throws {
        let session = try makeSession()
        // A session the registry does not list, running in the project the folder encodes.
        let usage = ProcessPathUsage(workingDirectories: ["/Users/someone/Projects/demo"])
        XCTAssertEqual(
            ClaudeScratchpadScanner.hold(session: session, activity: ClaudeSessionActivity(usage: usage, liveSessionIDs: []), now: Date()),
            .projectInUse
        )
        XCTAssertEqual(row(containing: session, in: scan(usage: usage))?.riskTier, .blocked)
    }

    func testProcessDeeperInTheProjectTreeAlsoBlocks() throws {
        let session = try makeSession()
        let usage = ProcessPathUsage(workingDirectories: ["/Users/someone/Projects/demo/apps/web"])
        XCTAssertEqual(
            ClaudeScratchpadScanner.hold(session: session, activity: ClaudeSessionActivity(usage: usage, liveSessionIDs: []), now: Date()),
            .projectInUse
        )
    }

    func testRecentActivityIsBlocked() throws {
        let session = try makeSession(age: false)
        XCTAssertEqual(row(containing: session, in: scan())?.riskTier, .blocked)
    }

    func testUnreadableProcessListOrRegistryBlocksEverything() throws {
        let session = try makeSession()
        XCTAssertEqual(row(containing: session, in: scan(usage: nil))?.riskTier, .blocked)
        XCTAssertEqual(row(containing: session, in: scan(live: nil))?.riskTier, .blocked)
    }

    func testFoldersThatAreNotSessionsAreIgnored() throws {
        try AIDevFixtures.makeFolder(root.appendingPathComponent("mc-ios-660"))
        try AIDevFixtures.makeFolder(root.appendingPathComponent(projectName).appendingPathComponent("not-a-session"))
        try AIDevFixtures.age(root)
        XCTAssertTrue(scan().isEmpty)
    }

    func testMissingRootGivesNoRowAndNoError() {
        let scanner = ClaudeScratchpadScanner(root: root.appendingPathComponent("absent"))
        XCTAssertTrue(scanner.scan(activity: ClaudeSessionActivity(usage: .nothingInUse, liveSessionIDs: [])).isEmpty)
    }

    // MARK: - Registry

    func testRegistryListsOnlySessionsWhoseProcessIsAlive() throws {
        let registry = root.appendingPathComponent(AIDevSpacePaths.claudeSessionRegistry)
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        try Data(#"{"pid":111,"sessionId":"AAA-live"}"#.utf8).write(to: registry.appendingPathComponent("111.json"))
        try Data(#"{"pid":222,"sessionId":"bbb-dead"}"#.utf8).write(to: registry.appendingPathComponent("222.json"))
        try Data("key".utf8).write(to: registry.appendingPathComponent("111.abc.key"))

        let live = ClaudeSessionRegistry.liveSessionIDs(homeDirectory: root, isAlive: { $0 == 111 })
        XCTAssertEqual(live, ["aaa-live"])
    }

    func testUnparsableRegistryEntryMakesStateUnknown() throws {
        let registry = root.appendingPathComponent(AIDevSpacePaths.claudeSessionRegistry)
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: registry.appendingPathComponent("333.json"))
        XCTAssertNil(ClaudeSessionRegistry.liveSessionIDs(homeDirectory: root, isAlive: { _ in true }))
        XCTAssertNil(ClaudeSessionRegistry.liveSessionIDs(homeDirectory: root.appendingPathComponent("nowhere")))
    }

    // MARK: - Re-check before the Trash

    func testRevalidatorHoldsAScratchpadAProcessStartedUsingSinceTheScan() async throws {
        let session = try makeSession()
        let cached = try XCTUnwrap(row(containing: session, in: scan()))
        XCTAssertEqual(cached.riskTier, .safe)

        let scratchpad = session.appendingPathComponent("scratchpad")
        children.append(try AIDevFixtures.spawnSleeper(in: scratchpad))
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: scratchpad)

        let revalidator = AIDevTrashRevalidator(scratchpadRoot: root, homeDirectory: root)
        let elsewhere = URL(fileURLWithPath: "/Users/someone/Downloads/file.dmg")
        let activity = ClaudeSessionActivity(usage: ProcessPathUsage.current(), liveSessionIDs: [])
        let (kept, held) = revalidator.partition(cached.urls + [elsewhere], activity: activity)
        XCTAssertEqual(held.map(\.path), [session.path])
        XCTAssertEqual(kept.map(\.path), [elsewhere.path])
    }

    func testHeldItemsAreReportedAsInUseNotAsSafetyGate() {
        let result = TrashBatchResult(attemptedCount: 1, succeededCount: 1, skippedCount: 0, totalReclaimedBytes: 10, items: [], errors: [])
            .addingInUse(2)
        XCTAssertEqual(result.inUseCount, 2)
        XCTAssertEqual(result.failedCount, 0)
        let summary = TrashBatchSummary(result: result)
        XCTAssertTrue(summary.details.contains { $0.contains("2 élément(s) laissé(s)") })
        XCTAssertFalse(summary.details.contains { $0.contains("SafetyGate") })
    }
}

/// The whole path: a scratchpad cached as free, a process starts using it, the user
/// trashes the selection: nothing moves, and the result says why.
@MainActor
final class ScratchpadTrashRecheckTests: XCTestCase {
    func testCachedFreeScratchpadNowInUseIsNotTrashed() async throws {
        let root = try AIDevFixtures.makeRoot("scratch_recheck")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = root.appendingPathComponent("-Users-someone-demo").appendingPathComponent(UUID().uuidString.lowercased())
        try AIDevFixtures.makeFolder(session.appendingPathComponent("scratchpad"))
        try AIDevFixtures.age(session)

        let cacheDirectory = root.appendingPathComponent("cache")
        let rows = ClaudeScratchpadScanner(root: root).scan(activity: ClaudeSessionActivity(usage: .nothingInUse, liveSessionIDs: []))
        let row = try XCTUnwrap(rows.first { $0.riskTier == .safe })
        CachedScanStore<SpaceSuggestion>(fileName: "space_advisor_extras_cache.plist", directory: cacheDirectory)
            .save(items: [row], scanDate: Date())

        let sleeper = try AIDevFixtures.spawnSleeper(in: session.appendingPathComponent("scratchpad"))
        defer { AIDevFixtures.stop(sleeper) }
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: session.appendingPathComponent("scratchpad"))

        let service = SpaceAdvisorStateService(
            cleanupState: CleanupStateService(customCacheDirectory: cacheDirectory),
            storageMapState: StorageMapStateService(customCacheDirectory: cacheDirectory),
            aiModelsState: AIModelsStateService(customCacheDirectory: cacheDirectory),
            appsState: AppsStateService(customCacheDirectory: cacheDirectory),
            trashService: TestFixtures.isolatedTrashService(in: root),
            customCacheDirectory: cacheDirectory,
            maintenanceRecorder: { _, _ in },
            trashRevalidator: AIDevTrashRevalidator(scratchpadRoot: root, homeDirectory: root),
            sessionActivity: { ClaudeSessionActivity(usage: ProcessPathUsage.current(), liveSessionIDs: []) }
        )
        let loaded = await waitUntil(timeout: 20) { service.suggestions.contains { $0.id == row.id } }
        XCTAssertTrue(loaded)
        service.toggleSelection(id: row.id)
        XCTAssertEqual(service.selectedCount, 1)
        service.executeSelectedTrash()
        let finished = await waitUntil(timeout: 20) { !service.isTrashing && service.lastTrashResult != nil }
        XCTAssertTrue(finished)

        let result = try XCTUnwrap(service.lastTrashResult)
        XCTAssertEqual(result.succeededCount, 0)
        XCTAssertEqual(result.inUseCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.path))
    }
}
