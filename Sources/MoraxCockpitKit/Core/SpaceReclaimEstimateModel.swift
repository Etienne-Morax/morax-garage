import Foundation
import Observation

/// Keeps the pre-computed « Libérer ≈ X » amount for the dashboard and the menu bar.
@Observable
@MainActor
public final class SpaceReclaimEstimateModel {
    public static let shared = SpaceReclaimEstimateModel()

    public private(set) var estimate: SpaceReclaimEstimate = .empty

    private let ledger: MoraxTrashLedger

    public init(ledger: MoraxTrashLedger = .shared) {
        self.ledger = ledger
    }

    /// Re-reads the ledger off the main actor; `safeToTrashBytes` comes from a scan the
    /// caller already holds (`nil` when it has none, as in the menu bar).
    public func refresh(safeToTrashBytes: Int64?) async {
        let ledger = self.ledger
        let trashBytes = await Task.detached(priority: .utility) { ledger.recordedBytes() }.value
        estimate = SpaceReclaimEstimate(
            moraxTrashBytes: trashBytes,
            safeToTrashBytes: safeToTrashBytes ?? estimate.safeToTrashBytes
        )
    }
}
