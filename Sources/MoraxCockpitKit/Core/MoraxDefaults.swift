import Foundation

/// Settings and secrets shared between the main app and the menu bar helper.
///
/// Both apps are unsandboxed, so the helper simply reads and writes the main app's
/// preferences domain: no App Group entitlement is needed, which keeps ad-hoc builds
/// from source working. Secrets stay with the main app: the helper never opens the
/// Keychain (its different signature would trigger a second access prompt) and
/// shows what the main app cached on disk instead.
public enum MoraxDefaults {
    /// Bundle identifier, and preferences domain, of the main app.
    public static let mainAppDomain = "com.morax.garage"
    /// Bundle identifier of the menu bar helper.
    public static let menuHelperBundleID = "com.morax.garage.menu"

    /// The main app's preferences, from whichever process asks.
    public nonisolated(unsafe) static let shared: UserDefaults = defaults(forBundleID: Bundle.main.bundleIdentifier)

    /// The helper reads cached figures only; the main app (and tests) read the Keychain.
    public static let canReadSecrets: Bool = canReadSecrets(bundleID: Bundle.main.bundleIdentifier)

    static func defaults(forBundleID bundleID: String?) -> UserDefaults {
        // `UserDefaults(suiteName:)` refuses the caller's own bundle identifier.
        guard bundleID != mainAppDomain else { return .standard }
        guard bundleID == menuHelperBundleID else { return .standard }
        return UserDefaults(suiteName: mainAppDomain) ?? .standard
    }

    static func canReadSecrets(bundleID: String?) -> Bool {
        bundleID != menuHelperBundleID
    }
}
