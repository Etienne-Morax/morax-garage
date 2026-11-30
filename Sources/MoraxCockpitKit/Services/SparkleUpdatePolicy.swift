import Foundation

/// Pure rules for the Sparkle updater of the public build. The app target owns the
/// Sparkle objects; this type only decides whether Sparkle may run and how often it checks,
/// so both stay testable without linking the framework.
public enum SparkleUpdatePolicy {
    /// Appcast attached to every public GitHub release (scripts/make-appcast.sh).
    public static let feedURL = URL(string: "https://github.com/\(UpdateService.repository)/releases/latest/download/appcast.xml")!

    /// Info.plist key written by scripts/build_app.sh only when a real key is configured.
    public static let publicKeyInfoKey = "SUPublicEDKey"

    /// Ed25519 public keys are 32 bytes, stored base64 encoded.
    static let ed25519PublicKeyByteCount = 32

    /// Sparkle refuses scheduled intervals under one hour.
    static let minimumCheckInterval: TimeInterval = 3_600
    static let dailyCheckInterval: TimeInterval = 86_400
    static let weeklyCheckInterval: TimeInterval = 604_800

    /// True when `value` decodes to an Ed25519 public key. The repository ships a
    /// placeholder until the key pair exists; with it Sparkle must stay off, since an
    /// updater without a valid key fails to start and shows an error to the user.
    public static func isUsablePublicKey(_ value: String?) -> Bool {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
              let data = Data(base64Encoded: trimmed) else {
            return false
        }
        return data.count == ed25519PublicKeyByteCount
    }

    public struct Schedule: Equatable, Sendable {
        public let automaticallyChecks: Bool
        public let checkInterval: TimeInterval

        public init(automaticallyChecks: Bool, checkInterval: TimeInterval) {
            self.automaticallyChecks = automaticallyChecks
            self.checkInterval = checkInterval
        }
    }

    /// Maps the existing update setting onto Sparkle's scheduler. Updates are never
    /// installed without asking: Sparkle shows its standard prompt when one is found.
    public static func schedule(for frequency: UpdateCheckFrequency) -> Schedule {
        switch frequency {
        case .disabled:
            return Schedule(automaticallyChecks: false, checkInterval: dailyCheckInterval)
        case .onLaunch:
            return Schedule(automaticallyChecks: true, checkInterval: minimumCheckInterval)
        case .silent, .daily:
            return Schedule(automaticallyChecks: true, checkInterval: dailyCheckInterval)
        case .weekly:
            return Schedule(automaticallyChecks: true, checkInterval: weeklyCheckInterval)
        }
    }
}
