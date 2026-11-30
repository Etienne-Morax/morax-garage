import Foundation

/// French wording of a trash batch result for the Gain d'espace tab.
///
/// Moving to the Trash frees nothing: the bytes stay on disk until the Trash is emptied,
/// and items that vanished since the scan are not SafetyGate refusals.
public struct TrashBatchSummary: Equatable, Sendable {
    public let headline: String
    /// One line per kind of item not moved; empty when everything moved.
    public let details: [String]

    public init(result: TrashBatchResult) {
        let moved = ByteCountFormatter.string(fromByteCount: result.totalReclaimedBytes, countStyle: .file)
        headline = result.succeededCount > 0
            ? String(localized: "\(result.succeededCount) élément(s) déplacé(s) vers la Corbeille : \(moved) restent sur le disque tant que la Corbeille n'est pas vidée.")
            : String(localized: "Aucun élément déplacé vers la Corbeille.")

        var lines: [String] = []
        if result.missingCount > 0 {
            lines.append(String(localized: "\(result.missingCount) élément(s) avaient déjà disparu depuis l'analyse."))
        }
        if result.inUseCount > 0 {
            lines.append(String(localized: "\(result.inUseCount) élément(s) laissé(s) : une session ou un processus les utilise depuis l'analyse."))
        }
        if result.blockedCount > 0 {
            lines.append(String(localized: "\(result.blockedCount) élément(s) bloqué(s) par SafetyGate."))
        }
        if result.failedCount > 0 {
            lines.append(String(localized: "\(result.failedCount) échec(s) : détails dans le journal des opérations."))
        }
        details = lines
    }
}
