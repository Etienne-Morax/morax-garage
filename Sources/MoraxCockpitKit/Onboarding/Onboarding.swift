import Foundation

/// The first-launch walkthrough: welcome, Full Disk Access, menu bar, accounts.
public enum OnboardingStep: Int, CaseIterable, Sendable {
    case welcome
    case fullDiskAccess
    case menuBar
    case accounts

    public var title: String {
        switch self {
        case .welcome: return String(localized: "Bienvenue dans Morax Garage")
        case .fullDiskAccess: return String(localized: "Accès complet au disque")
        case .menuBar: return String(localized: "Barre des menus")
        case .accounts: return String(localized: "Comptes (facultatif)")
        }
    }

    public var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    public var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
    public var isLast: Bool { next == nil }
}

/// Whether the walkthrough was finished or skipped. Bumping `currentVersion` shows it
/// again after a change worth walking through.
public struct OnboardingStore: @unchecked Sendable {
    public static let completedVersionKey = "morax_onboarding_completed_version"
    public static let currentVersion = 1

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var shouldShow: Bool {
        defaults.integer(forKey: Self.completedVersionKey) < Self.currentVersion
    }

    /// Finished or skipped: either way it does not come back on its own.
    public func markCompleted() {
        defaults.set(Self.currentVersion, forKey: Self.completedVersionKey)
    }

    /// "Revoir l'accueil" in Settings.
    public func reset() {
        defaults.removeObject(forKey: Self.completedVersionKey)
    }
}
