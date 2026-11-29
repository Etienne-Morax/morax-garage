import XCTest
import Foundation
@testable import MoraxCockpitKit

final class TrashServiceTests: XCTestCase {
    
    func testTrashSingleFixtureFile() throws {
        try TestFixtures.withTempDirectory(prefix: "trash_test") { tempDir in
            let logDir = tempDir.appendingPathComponent("logs")
            let customLog = OperationLog(customLogDirectory: logDir)
            let trashService = TrashService(operationLog: customLog, fileTrasher: TestFixtures.fakeTrasher(trashDirectory: tempDir.appendingPathComponent("FakeTrash")))
            
            let fileURL = tempDir.appendingPathComponent("victim.txt")
            let testContent = "data to be moved to trash safely"
            try testContent.data(using: .utf8)?.write(to: fileURL)
            
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            
            let result = try trashService.trashItem(url: fileURL, scanRoot: tempDir)
            
            XCTAssertTrue(result.isSuccess)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
            XCTAssertNotNil(result.trashedURL)
            XCTAssertGreaterThan(result.sizeBytes, 0)
            
            // Check that log entry was written
            let entries = customLog.readEntries()
            XCTAssertFalse(entries.isEmpty)
            XCTAssertEqual(entries.first?.action, "TRASH")
            XCTAssertEqual(entries.first?.outcome, "SUCCESS")
        }
    }
    
    func testTrashProtectedPathFailsAndLogs() throws {
        try TestFixtures.withTempDirectory(prefix: "trash_safety_test") { tempDir in
            let logDir = tempDir.appendingPathComponent("logs")
            let customLog = OperationLog(customLogDirectory: logDir)
            let trashService = TrashService(operationLog: customLog, fileTrasher: TestFixtures.fakeTrasher(trashDirectory: tempDir.appendingPathComponent("FakeTrash")))
            
            let systemURL = URL(fileURLWithPath: "/System/Library")
            
            XCTAssertThrowsError(try trashService.trashItem(url: systemURL, scanRoot: nil))
            
            let entries = customLog.readEntries(errorsOnly: true)
            XCTAssertFalse(entries.isEmpty)
            XCTAssertEqual(entries.first?.outcome, "BLOCKED")
        }
    }
    
    func testTrashBatchProcessing() async throws {
        try await TestFixtures.withTempDirectoryAsync(prefix: "trash_batch_test") { tempDir in
            let logDir = tempDir.appendingPathComponent("logs")
            let customLog = OperationLog(customLogDirectory: logDir)
            let trashService = TrashService(operationLog: customLog, fileTrasher: TestFixtures.fakeTrasher(trashDirectory: tempDir.appendingPathComponent("FakeTrash")))
            
            var urls: [URL] = []
            for i in 1...10 {
                let fileURL = tempDir.appendingPathComponent("file_\(i).dat")
                try "test data \(i)".data(using: .utf8)?.write(to: fileURL)
                urls.append(fileURL)
            }
            
            final class Counter: @unchecked Sendable {
                var updates: [(Int, Int)] = []
                let lock = NSLock()
                func add(_ done: Int, _ total: Int) {
                    lock.lock()
                    defer { lock.unlock() }
                    updates.append((done, total))
                }
            }
            let counter = Counter()
            let batchResult = try await trashService.trashBatch(urls: urls, scanRoot: tempDir) { done, total in
                counter.add(done, total)
            }
            
            XCTAssertEqual(batchResult.attemptedCount, 10)
            XCTAssertEqual(batchResult.succeededCount, 10)
            XCTAssertEqual(batchResult.skippedCount, 0)
            XCTAssertGreaterThan(batchResult.totalReclaimedBytes, 0)
            XCTAssertFalse(counter.updates.isEmpty)
            
            for url in urls {
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            }
        }
    }

    func testBatchCountsVanishedItemsApartFromSafetyGateRefusals() async throws {
        try await TestFixtures.withTempDirectoryAsync(prefix: "trash_outcomes_test") { tempDir in
            let customLog = OperationLog(customLogDirectory: tempDir.appendingPathComponent("logs"))
            let trashService = TrashService(
                operationLog: customLog,
                fileTrasher: TestFixtures.fakeTrasher(trashDirectory: tempDir.appendingPathComponent("FakeTrash"))
            )
            let scanRoot = tempDir.appendingPathComponent("scan")
            try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)

            let present = scanRoot.appendingPathComponent("present.cache")
            try Data("cache".utf8).write(to: present)
            // Removed between the scan and the click, e.g. by a build in that worktree.
            let vanished = scanRoot.appendingPathComponent("vanished.cache")
            // Became a link to somewhere outside its scan root: SafetyGate refuses it.
            let outside = tempDir.appendingPathComponent("outside")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            let escaping = scanRoot.appendingPathComponent("escaping")
            try FileManager.default.createSymbolicLink(at: escaping, withDestinationURL: outside)

            let result = try await trashService.trashBatch(
                requests: [present, vanished, escaping].map { TrashRequest(url: $0, scanRoot: scanRoot) }
            )

            XCTAssertEqual(result.succeededCount, 1)
            XCTAssertEqual(result.missingCount, 1)
            XCTAssertEqual(result.blockedCount, 1)
            XCTAssertEqual(result.failedCount, 0)
            XCTAssertEqual(result.skippedCount, 2)
            XCTAssertEqual(result.items.first { $0.sourceURL == vanished }?.outcome, .missing)
            XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
            let errorOutcomes = customLog.readEntries(errorsOnly: true).map(\.outcome)
            XCTAssertFalse(errorOutcomes.contains("FAILED"), "A vanished item is not a failure: \(errorOutcomes)")
        }
    }
}

final class TrashBatchSummaryTests: XCTestCase {
    func testVanishedItemsAreNotBlamedOnSafetyGateAndTrashedBytesAreNotCalledFreed() {
        // The 27/11 run: 84 items moved, 9 already gone, none refused.
        let result = TrashBatchResult(
            attemptedCount: 93,
            succeededCount: 84,
            skippedCount: 9,
            totalReclaimedBytes: 30_240_000_000,
            items: [],
            errors: [],
            missingCount: 9
        )

        let summary = TrashBatchSummary(result: result)

        XCTAssertTrue(summary.headline.contains("restent sur le disque"), summary.headline)
        XCTAssertFalse(summary.headline.contains("récupérés"), summary.headline)
        XCTAssertEqual(summary.details, ["9 élément(s) avaient déjà disparu depuis l'analyse."])
    }

    func testEachKindOfSkippedItemGetsItsOwnLine() {
        let result = TrashBatchResult(
            attemptedCount: 6,
            succeededCount: 0,
            skippedCount: 6,
            totalReclaimedBytes: 0,
            items: [],
            errors: [],
            missingCount: 1,
            blockedCount: 2
        )

        let summary = TrashBatchSummary(result: result)

        XCTAssertEqual(summary.headline, "Aucun élément déplacé vers la Corbeille.")
        XCTAssertEqual(summary.details, [
            "1 élément(s) avaient déjà disparu depuis l'analyse.",
            "2 élément(s) bloqué(s) par SafetyGate.",
            "3 échec(s) : détails dans le journal des opérations."
        ])
    }
}
