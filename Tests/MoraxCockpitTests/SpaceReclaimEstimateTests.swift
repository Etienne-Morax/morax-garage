import XCTest
import Foundation
@testable import MoraxCockpitKit

/// The « Libérer ≈ X » amount is known before the click and the result says what was
/// measured, not what was planned.
final class SpaceReclaimEstimateTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("estimate_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    func testButtonTitleShowsTheKnownTotal() {
        let estimate = SpaceReclaimEstimate(moraxTrashBytes: 2_000_000_000, safeToTrashBytes: 1_000_000_000)
        XCTAssertEqual(estimate.totalBytes, 3_000_000_000)
        XCTAssertEqual(estimate.buttonTitle, "Libérer ≈ \(SpaceReclaimEstimate.formatted(3_000_000_000))")
        XCTAssertTrue(estimate.breakdown.contains("Corbeille Morax"))
        XCTAssertTrue(estimate.breakdown.contains("Gain d'espace sûr"))
    }

    func testNothingKnownKeepsThePlainTitle() {
        XCTAssertEqual(SpaceReclaimEstimate.empty.buttonTitle, "Libérer l'espace")
        XCTAssertEqual(SpaceReclaimEstimate(moraxTrashBytes: -5, safeToTrashBytes: 0).totalBytes, 0)
    }

    @MainActor
    func testModelReadsTheLedgerWithoutScanning() async throws {
        let ledger = MoraxTrashLedger(fileURL: root.appendingPathComponent("ledger.json"))
        let trashed = root.appendingPathComponent("Trash/item.bin")
        try FileManager.default.createDirectory(at: trashed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 10).write(to: trashed)
        XCTAssertTrue(ledger.record(originalURL: root.appendingPathComponent("item.bin"), trashedURL: trashed, sizeBytes: 5_000))

        let model = SpaceReclaimEstimateModel(ledger: ledger)
        await model.refresh(safeToTrashBytes: 7_000)
        XCTAssertEqual(model.estimate, SpaceReclaimEstimate(moraxTrashBytes: 5_000, safeToTrashBytes: 7_000))

        // The menu bar has no scan: it keeps the last known safe amount.
        await model.refresh(safeToTrashBytes: nil)
        XCTAssertEqual(model.estimate.safeToTrashBytes, 7_000)
    }

    func testPurgeResultReportsMeasuredGainWhenKnown() {
        let measured = ClaudePurgeResult(freedBytes: 9_000_000, removedCount: 3, failures: [], volumeGainBytes: 4_000_000)
        XCTAssertTrue(measured.gainLine.contains("mesuré"))
        XCTAssertTrue(measured.gainLine.hasPrefix(SpaceReclaimEstimate.formatted(4_000_000)))

        let unmeasured = ClaudePurgeResult(freedBytes: 9_000_000, removedCount: 3, failures: [], volumeGainBytes: nil)
        XCTAssertEqual(unmeasured.gainLine, "\(SpaceReclaimEstimate.formatted(9_000_000)) supprimés")
    }
}
