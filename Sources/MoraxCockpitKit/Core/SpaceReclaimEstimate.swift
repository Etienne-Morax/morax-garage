import Foundation

/// What « Libérer l'espace » can free, known before the click: computed from what is
/// already recorded (the Trash ledger, the last Gain d'espace scan), never from a new scan.
public struct SpaceReclaimEstimate: Equatable, Sendable {
    /// Items Morax put in the Trash, as recorded (re-checked only when the sheet opens).
    public let moraxTrashBytes: Int64
    /// Safe Gain d'espace rows the app can trash directly, from the cached scan.
    public let safeToTrashBytes: Int64

    public init(moraxTrashBytes: Int64, safeToTrashBytes: Int64) {
        self.moraxTrashBytes = max(0, moraxTrashBytes)
        self.safeToTrashBytes = max(0, safeToTrashBytes)
    }

    public static let empty = SpaceReclaimEstimate(moraxTrashBytes: 0, safeToTrashBytes: 0)

    public var totalBytes: Int64 { moraxTrashBytes + safeToTrashBytes }

    /// Dashboard and menu bar button text.
    public var buttonTitle: String {
        totalBytes > 0 ? String(localized: "Libérer ≈ \(Self.formatted(totalBytes))") : String(localized: "Libérer l'espace")
    }

    /// Where the amount comes from; the Claude builds and caches are measured on click.
    public var breakdown: String {
        var parts: [String] = []
        if moraxTrashBytes > 0 { parts.append(String(localized: "Corbeille Morax \(Self.formatted(moraxTrashBytes))")) }
        if safeToTrashBytes > 0 { parts.append(String(localized: "Gain d'espace sûr \(Self.formatted(safeToTrashBytes))")) }
        let known = parts.isEmpty ? String(localized: "Rien de connu à libérer") : parts.joined(separator: " · ")
        return String(localized: "\(known). Builds, caches et restes de sessions Claude mesurés à l'ouverture.")
    }

    public static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

extension MoraxTrashLedger {
    /// Recorded size of every entry, without re-checking them.
    public func recordedBytes() -> Int64 {
        entries().reduce(0) { $0 + $1.sizeBytes }
    }
}

extension ClaudePurgeResult {
    /// Result line that reports the measured gain on the volume when it could be read,
    /// and otherwise says the figure is the deleted size, not freed space.
    public var gainLine: String {
        if let gain = volumeGainBytes, gain > 0 {
            return String(localized: "\(SpaceReclaimEstimate.formatted(gain)) libérés (mesuré sur le disque)")
        }
        return String(localized: "\(SpaceReclaimEstimate.formatted(freedBytes)) supprimés")
    }
}
