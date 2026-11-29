import XCTest
import Foundation
import os
@testable import MoraxCockpitKit

/// Exercises `CleanupStateService.executeTrash`, the real deletion flow, on isolated
/// instances: temp cache directory, fake trasher (never the user's ~/.Trash), private
/// staging service and stub scanners.
@MainActor
final class CleanupExecuteTrashTests: XCTestCase {
    private static let waitTimeout: TimeInterval = 5
    private static let pollInterval: UInt64 = 10_000_000 // 10 ms

    private var rootDir: URL!
    private var cacheDir: URL!
    private var scanDir: URL!

    override func setUp() async throws {
        rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CleanupExecuteTrash-\(UUID().uuidString)")
        cacheDir = rootDir.appendingPathComponent("cache")
        scanDir = rootDir.appendingPathComponent("scan")
        try FileManager.default.createDirectory(at: scanDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let rootDir {
            try? FileManager.default.removeItem(at: rootDir)
        }
    }

    // MARK: - Helpers

    private func makeService(
        failing: Set<String> = [],
        scanRunner: CleanupStateService.ScanRunner? = nil,
        maintenanceRecorder: CleanupStateService.MaintenanceRecorder? = nil
    ) -> CleanupStateService {
        CleanupStateService(
            customCacheDirectory: cacheDir,
            trashService: TestFixtures.isolatedTrashService(in: rootDir, failing: failing),
            stagingService: CleanupStagingService(),
            scanRunner: scanRunner,
            maintenanceRecorder: maintenanceRecorder ?? { _, _ in }
        )
    }

    /// Creates a file and a selected FileItem whose modification date matches the disk,
    /// so the stale-item gate lets it through.
    private func makeItem(_ name: String, tier: RiskTier = .safe, in directory: URL? = nil) throws -> FileItem {
        let url = (directory ?? scanDir).appendingPathComponent(name)
        try Data("cache \(name)".utf8).write(to: url)
        return try item(for: url, tier: tier)
    }

    /// Creates a sparse file of `logicalSize` bytes (no real disk use) and its selected FileItem.
    private func makeSparseItem(_ name: String, logicalSize: Int64, tier: RiskTier) throws -> FileItem {
        let url = scanDir.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(logicalSize))
        try handle.close()
        return try item(for: url, tier: tier, sizeBytes: logicalSize)
    }

    private func item(for url: URL, tier: RiskTier = .safe, sizeBytes: Int64 = 16) throws -> FileItem {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let modified = try XCTUnwrap(attributes[.modificationDate] as? Date)
        return FileItem(
            url: url,
            sizeBytes: sizeBytes,
            modifiedDate: modified,
            category: .resolveRenderCache,
            riskTier: tier,
            isSelected: true
        )
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(Self.waitTimeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for condition", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: Self.pollInterval)
        }
    }

    private func waitForTrashToFinish(_ service: CleanupStateService) async throws {
        try await waitUntil {
            if case .trashing = service.flowState { return false }
            return true
        }
    }

    private func completedResult(_ service: CleanupStateService) throws -> TrashBatchResult {
        guard case .completed(let result) = service.flowState else {
            XCTFail("Expected .completed, got \(service.flowState)")
            throw XCTSkip("flow did not complete")
        }
        return result
    }

    // MARK: - Morax One maintenance signal

    func testCompletedCleanupReportsOneMaintenanceWithItsStartAndEnd() async throws {
        var recorded: [(startedAt: Date, completedAt: Date)] = []
        let service = makeService(failing: ["locked.cache"], maintenanceRecorder: { startedAt, completedAt in
            recorded.append((startedAt, completedAt))
        })
        service.scannedItems = [try makeItem("a.cache"), try makeItem("locked.cache")]
        service.flowState = .results
        let before = Date()

        service.executeTrash()
        try await waitForTrashToFinish(service)

        _ = try completedResult(service)
        XCTAssertEqual(recorded.count, 1, "One cleanup is one maintenance, whatever its size")
        let entry = try XCTUnwrap(recorded.first)
        XCTAssertGreaterThanOrEqual(entry.startedAt, before)
        XCTAssertLessThanOrEqual(entry.startedAt, entry.completedAt)
    }

    func testCleanupThatMovedNothingReportsNoMaintenance() async throws {
        var recordedCount = 0
        let service = makeService(failing: ["locked.cache"], maintenanceRecorder: { _, _ in recordedCount += 1 })
        service.scannedItems = [try makeItem("locked.cache")]
        service.flowState = .results

        service.executeTrash()
        try await waitForTrashToFinish(service)

        let result = try completedResult(service)
        XCTAssertEqual(result.succeededCount, 0)
        XCTAssertEqual(recordedCount, 0, "A cleanup that moved nothing is not a maintenance")
    }

    // MARK: - Partial failure

    func testRemovesOnlySuccessfullyTrashedItemsAndKeepsFailedOnesListed() async throws {
        let service = makeService(failing: ["locked.cache"])
        let ok1 = try makeItem("a.cache")
        let failed = try makeItem("locked.cache")
        let ok2 = try makeItem("b.cache")
        service.scannedItems = [ok1, failed, ok2]
        service.flowState = .results

        service.executeTrash()
        try await waitForTrashToFinish(service)

        let result = try completedResult(service)
        XCTAssertEqual(result.succeededCount, 2)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(result.errors.contains { $0.contains("locked.cache") }, "The failure must be reported")

        XCTAssertEqual(service.scannedItems.map(\.url), [failed.url], "The failed item must stay listed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: failed.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ok1.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ok2.url.path))
        XCTAssertEqual(service.cachedSnapshots[ScannerType.resolve.id]?.items.map(\.url), [failed.url])

        // The persisted cache keeps the failed item too (writes are asynchronous).
        let resolveID = ScannerType.resolve.id
        let cacheDir = self.cacheDir!
        try await waitUntil {
            CleanupStateService(customCacheDirectory: cacheDir).cachedSnapshots[resolveID]?.items.map(\.url) == [failed.url]
        }
    }

    func testBatchRefusedAsAWholeReportsErrorAndKeepsEveryItem() async throws {
        let service = makeService()
        // A rebuild-cost item whose logical size exceeds the 20 GiB batch cap.
        let huge = try makeSparseItem("huge.cache", logicalSize: SafetyGate.maxBatchSizeBytes + 1, tier: .rebuildCost)
        let small = try makeItem("small.cache")
        service.scannedItems = [huge, small]
        service.flowState = .results

        service.executeTrash()
        try await waitUntil { service.flowState == .results && service.lastTrashErrorMessage != nil }

        XCTAssertEqual(service.scannedItems.map(\.url), [huge.url, small.url])
        XCTAssertTrue(FileManager.default.fileExists(atPath: huge.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: small.url.path), "Nothing may move when the batch is refused")
        let message = try XCTUnwrap(service.lastTrashErrorMessage)
        XCTAssertTrue(message.contains("exceeds the safety cap"), message)
    }

    func testSafeOnlyBatchOverTheSizeCapIsTrashed() async throws {
        let service = makeService()
        // Regenerable caches only: the 20 GiB batch cap does not apply.
        let huge = try makeSparseItem("huge.cache", logicalSize: SafetyGate.maxBatchSizeBytes + 1, tier: .safe)
        let small = try makeItem("small.cache")
        service.scannedItems = [huge, small]
        service.flowState = .results

        service.executeTrash()
        try await waitForTrashToFinish(service)

        let result = try completedResult(service)
        XCTAssertNil(service.lastTrashErrorMessage)
        XCTAssertEqual(result.succeededCount, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: huge.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: small.url.path))
        XCTAssertTrue(service.scannedItems.isEmpty)
    }

    func testRefusedBatchMessageReportsTheFullBatchSize() async throws {
        let service = makeService()
        let extraSize: Int64 = 1024 * 1024 * 1024
        // The first item alone crosses the cap; the message must still count the second one.
        let huge = try makeSparseItem("huge.cache", logicalSize: SafetyGate.maxBatchSizeBytes + 1, tier: .rebuildCost)
        let extra = try makeSparseItem("extra.cache", logicalSize: extraSize, tier: .safe)
        service.scannedItems = [huge, extra]
        service.flowState = .results

        service.executeTrash()
        try await waitUntil { service.flowState == .results && service.lastTrashErrorMessage != nil }

        let message = try XCTUnwrap(service.lastTrashErrorMessage)
        let expectedTotal = ByteCountFormatter.string(
            fromByteCount: SafetyGate.maxBatchSizeBytes + 1 + extraSize,
            countStyle: .file
        )
        XCTAssertTrue(message.contains("Batch size \(expectedTotal) exceeds"), message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: extra.url.path))
    }

    // MARK: - Batch size preflight

    func testSelectionPreflightFlagsOnlyOversizedBatchesWithNonSafeItems() throws {
        let service = makeService()
        let overCap = SafetyGate.maxBatchSizeBytes + 1
        func fileItem(_ name: String, size: Int64, tier: RiskTier, selected: Bool = true) -> FileItem {
            FileItem(url: scanDir.appendingPathComponent(name), sizeBytes: size, modifiedDate: Date(),
                     category: .devToolCaches, riskTier: tier, isSelected: selected)
        }

        service.scannedItems = [fileItem("npm", size: overCap, tier: .safe)]
        XCTAssertFalse(service.selectionExceedsBatchSizeCap, "Safe-only selections are not capped")

        service.scannedItems = [fileItem("npm", size: SafetyGate.maxBatchSizeBytes - 16, tier: .safe), fileItem("DerivedData", size: 16, tier: .rebuildCost)]
        XCTAssertFalse(service.selectionExceedsBatchSizeCap, "Exactly at the cap is allowed")

        service.scannedItems = [fileItem("npm", size: overCap, tier: .safe), fileItem("DerivedData", size: 16, tier: .rebuildCost)]
        XCTAssertTrue(service.selectionExceedsBatchSizeCap)

        service.scannedItems = [fileItem("npm", size: overCap, tier: .safe), fileItem("DerivedData", size: 16, tier: .rebuildCost, selected: false)]
        XCTAssertFalse(service.selectionExceedsBatchSizeCap, "Unselected items do not count")
    }

    func testConfirmedLargeBatchExceedingCapSucceeds() async throws {
        let service = makeService()
        let hugeURL = scanDir.appendingPathComponent("huge-confirmed.cache")
        XCTAssertTrue(FileManager.default.createFile(atPath: hugeURL.path, contents: nil))
        let handle = try FileHandle(forWritingTo: hugeURL)
        try handle.truncate(atOffset: UInt64(SafetyGate.maxBatchSizeBytes) + 1)
        try handle.close()
        // A rebuild-cost item keeps the batch cap in force: only the confirmation lifts it.
        let huge = try item(for: hugeURL, tier: .rebuildCost)
        service.scannedItems = [huge]
        service.flowState = .results

        service.executeTrash(allowLargeBatch: true)
        try await waitForTrashToFinish(service)

        let result = try completedResult(service)
        XCTAssertEqual(result.succeededCount, 1)
        XCTAssertNil(service.lastTrashErrorMessage)
        XCTAssertTrue(service.scannedItems.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: hugeURL.path))
    }

    func testDismissTrashErrorClearsBannerMessage() async throws {
        let service = makeService()
        let hugeURL = scanDir.appendingPathComponent("huge-dismiss.cache")
        XCTAssertTrue(FileManager.default.createFile(atPath: hugeURL.path, contents: nil))
        let handle = try FileHandle(forWritingTo: hugeURL)
        try handle.truncate(atOffset: UInt64(SafetyGate.maxBatchSizeBytes) + 1)
        try handle.close()
        let huge = try item(for: hugeURL, tier: .rebuildCost)
        service.scannedItems = [huge]
        service.flowState = .results

        service.executeTrash()
        try await waitUntil { service.flowState == .results && service.lastTrashErrorMessage != nil }

        service.dismissTrashError()
        XCTAssertNil(service.lastTrashErrorMessage)
    }

    // MARK: - Symlink escape

    func testRefusesItemThatResolvesOutsideItsScanRoot() async throws {
        let service = makeService()
        let outsideDir = rootDir.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let precious = outsideDir.appendingPathComponent("precious.txt")
        try Data("user data".utf8).write(to: precious)

        // The scanned "cache" entry was replaced by a link pointing outside its directory.
        let linkURL = scanDir.appendingPathComponent("escaped.cache")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: precious)
        let escaped = try item(for: linkURL)
        let regular = try makeItem("regular.cache")
        service.scannedItems = [escaped, regular]
        service.flowState = .results

        service.executeTrash()
        try await waitForTrashToFinish(service)

        let result = try completedResult(service)
        XCTAssertEqual(result.succeededCount, 1)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(result.errors.contains { $0.contains("Symlink escape detected") }, "\(result.errors)")

        XCTAssertTrue(FileManager.default.fileExists(atPath: precious.path))
        let linkStillThere = (try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)) != nil
        XCTAssertTrue(linkStillThere, "The refused link must not be moved")
        XCTAssertEqual(service.scannedItems.map(\.url), [linkURL], "The refused item stays listed")
    }

    // MARK: - Gates

    func testRefusesDestructiveItemsWithoutConfirmation() async throws {
        let service = makeService()
        let destructive = try makeItem("db.cache", tier: .destructive)
        service.scannedItems = [destructive]
        service.flowState = .confirming

        service.executeTrash(confirmDestructive: false)

        XCTAssertEqual(service.flowState, .results)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destructive.url.path))
        XCTAssertEqual(service.scannedItems.count, 1)
    }

    func testSkipsItemsModifiedSinceScan() async throws {
        let service = makeService()
        let fresh = try makeItem("fresh.cache")
        let changedURL = scanDir.appendingPathComponent("changed.cache")
        try Data("x".utf8).write(to: changedURL)
        let changed = FileItem(
            url: changedURL,
            sizeBytes: 1,
            modifiedDate: Date(timeIntervalSince1970: 0),
            category: .resolveRenderCache,
            riskTier: .safe,
            isSelected: true
        )
        service.scannedItems = [fresh, changed]

        service.executeTrash()
        try await waitForTrashToFinish(service)

        XCTAssertEqual(service.staleSkippedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: changedURL.path))
        XCTAssertEqual(service.scannedItems.map(\.url), [changedURL])
    }

    func testStagedItemsAreClearedOnlyWhenTrashed() async throws {
        let staging = CleanupStagingService()
        let service = CleanupStateService(
            customCacheDirectory: cacheDir,
            trashService: TestFixtures.isolatedTrashService(in: rootDir, failing: ["keep.tmp"]),
            stagingService: staging
        )
        let gone = try makeItem("gone.tmp")
        let kept = try makeItem("keep.tmp")
        for item in [gone, kept] {
            staging.stageNode(StorageNode(url: item.url, name: item.name, logicalSizeBytes: 16, allocatedSizeBytes: 16, category: .other))
        }
        XCTAssertEqual(staging.stagedItems.count, 2)
        service.scannedItems = [gone, kept]

        service.executeTrash()
        try await waitForTrashToFinish(service)

        XCTAssertEqual(staging.stagedItems.map(\.url), [kept.url])
    }

    // MARK: - Instance isolation (no writes through the singleton)

    func testEstimateWritesIntoTheInstanceThatRanIt() async throws {
        let stub = try makeItem("estimated.cache")
        let service = makeService(scanRunner: { _, _ in [stub] })

        service.estimate(scanner: .resolve)
        try await waitUntil { !service.isEstimating }

        XCTAssertEqual(service.cachedSnapshots[ScannerType.resolve.id]?.items.map(\.url), [stub.url])
        XCTAssertEqual(service.scannedItems.map(\.url), [stub.url])
    }

    func testCancelledScanDoesNotPublishLateResults() async throws {
        let stub = try makeItem("late.cache")
        let runnerReturned = OSAllocatedUnfairLock(initialState: false)
        let service = makeService(scanRunner: { _, _ in
            try? await Task.sleep(nanoseconds: 50_000_000)
            defer { runnerReturned.withLock { $0 = true } }
            return [stub]
        })

        service.startScan()
        service.cancelScan()
        // Join on the runner handing its late results back; only a main-actor hop
        // separates that from a (wrong) publication.
        try await waitUntil { runnerReturned.withLock { $0 } }
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(service.flowState, .idle)
        XCTAssertFalse(service.isScanning)
        XCTAssertTrue(service.scannedItems.isEmpty)
    }

    func testOlderEstimateDoesNotOverwriteFresherScan() async throws {
        let estimated = try makeItem("old-estimate.cache")
        let scanned = try makeItem("fresh-scan.cache")
        // Estimation runs at .utility priority and is slow; the scan runs at .userInitiated.
        let service = makeService(scanRunner: { _, _ in
            if Task.currentPriority == .utility {
                try? await Task.sleep(nanoseconds: 150_000_000)
                return [estimated]
            }
            return [scanned]
        })

        service.estimate(scanner: .resolve)
        service.startScan()
        try await waitUntil { service.flowState == .results && !service.isEstimating }

        XCTAssertEqual(service.scannedItems.map(\.url), [scanned.url])
        XCTAssertEqual(service.cachedSnapshots[ScannerType.resolve.id]?.items.map(\.url), [scanned.url])
    }

    // MARK: - Recurring cache purge

    func testRecurringPurgePreselectsOnlySafeItemsAndWaitsForConfirmation() async throws {
        let safe = FileItem(url: scanDir.appendingPathComponent("npm"), sizeBytes: 64, modifiedDate: Date(),
                            category: .devToolCaches, riskTier: .safe)
        let xcodeOpen = FileItem(url: scanDir.appendingPathComponent("DerivedData"), sizeBytes: 64, modifiedDate: Date(),
                                 category: .devXcodeDerivedData, riskTier: .rebuildCost)
        let scannedTypes = OSAllocatedUnfairLock(initialState: [ScannerType]())
        let service = makeService(scanRunner: { scanner, _ in
            scannedTypes.withLock { $0.append(scanner) }
            return [safe, xcodeOpen]
        })

        service.startRecurringCachePurge()
        try await waitUntil { service.flowState == .results }

        XCTAssertEqual(scannedTypes.withLock { $0 }, [.recurring])
        XCTAssertEqual(service.selectedScanner, .recurring)
        XCTAssertEqual(service.scannedItems.filter(\.isSelected).map(\.url), [safe.url])
        XCTAssertFalse(service.isConfirming, "Nothing may move before the user confirms")
    }

    func testRegularScanAfterRecurringPurgeSelectsNothing() async throws {
        let safe = FileItem(url: scanDir.appendingPathComponent("npm"), sizeBytes: 64, modifiedDate: Date(),
                            category: .devToolCaches, riskTier: .safe)
        let service = makeService(scanRunner: { _, _ in [safe] })

        service.startRecurringCachePurge()
        service.cancelScan()
        service.startScan()
        try await waitUntil { service.flowState == .results }

        XCTAssertTrue(service.scannedItems.allSatisfy { !$0.isSelected })
    }
}
