import Foundation

/// What the « Libérer l'espace » purge can remove, grouped the way the user decides on it.
///
/// Every category only holds what rebuilds or downloads again on its own: dependency and
/// build folders git ignores (in Claude worktrees and in the user's projects), simulator
/// content, device symbols Xcode copies again, superseded Claude Code binaries, idle Xcode
/// build products, and caches tools and apps refill. Code, branches, conversations, Claude
/// temp folders (macOS clears them after three days, and open sessions still use them),
/// originals and the Claude app's own data are never part of a plan.
public enum ClaudePurgeCategory: String, CaseIterable, Sendable, Identifiable {
    case idleWorktreeArtifacts
    case recentWorktreeArtifacts
    case idleProjectArtifacts
    case recentProjectArtifacts
    case simulators
    case deviceSupport
    case claudeCodeVersions
    case derivedData
    case toolCaches
    case appCaches
    case photoPreviews

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .idleWorktreeArtifacts: return String(localized: "Worktrees Claude inactifs")
        case .recentWorktreeArtifacts: return String(localized: "Worktrees Claude utilisés récemment")
        case .idleProjectArtifacts: return String(localized: "Projets inactifs")
        case .recentProjectArtifacts: return String(localized: "Projets utilisés récemment")
        case .simulators: return String(localized: "Simulateurs iOS éteints")
        case .deviceSupport: return String(localized: "Symboles des appareils iOS")
        case .claudeCodeVersions: return String(localized: "Anciennes versions de Claude Code")
        case .derivedData: return "DerivedData Xcode"
        case .toolCaches: return String(localized: "Caches des outils de dev")
        case .appCaches: return String(localized: "Caches d'applications")
        case .photoPreviews: return String(localized: "Aperçus Lightroom et Capture One")
        }
    }

    public var detail: String {
        switch self {
        case .idleWorktreeArtifacts:
            return String(localized: "node_modules, .next, .build… des worktrees en réserve ou sans activité depuis 24 h. Réinstallés au prochain build.")
        case .recentWorktreeArtifacts:
            return String(localized: "Mêmes dossiers, dans des worktrees actifs ces dernières 24 h : la session devra réinstaller ses dépendances.")
        case .idleProjectArtifacts:
            return String(localized: "node_modules, .build, .venv… ignorés par git dans vos projets sans activité depuis 24 h. Réinstallés au prochain build.")
        case .recentProjectArtifacts:
            return String(localized: "Mêmes dossiers, dans des projets actifs ces dernières 24 h : il faudra réinstaller les dépendances.")
        case .simulators:
            return String(localized: "Remise à zéro des simulateurs éteints (apps de test, données). Les simulateurs restent disponibles.")
        case .deviceSupport:
            return String(localized: "Symboles copiés par Xcode depuis chaque iPhone ou iPad branché, inutilisés depuis 24 h. Recopiés à la prochaine connexion.")
        case .claudeCodeVersions:
            return String(localized: "Binaires de versions remplacées. Gardées : la version du lanceur, la plus récente et celles qu'une session exécute encore.")
        case .derivedData:
            return String(localized: "Produits de build Xcode inchangés depuis 1 h. Reconstruits au prochain build.")
        case .toolCaches:
            return String(localized: "Téléchargements npm, uv, pip, Yarn, Homebrew, CocoaPods, SwiftPM et anciens navigateurs Playwright. Retéléchargés au besoin.")
        case .appCaches:
            return String(localized: "Aftershoot, Antigravity, CapCut, Camera Raw, mises à jour Google. Recréés par chaque app, jamais vidés tant qu'elle est ouverte.")
        case .photoPreviews:
            return String(localized: "Recalculés depuis les originaux. Si les originaux sont sur un disque débranché, vignettes grises jusqu'à son retour.")
        }
    }

    public var symbolName: String {
        switch self {
        case .idleWorktreeArtifacts: return "shippingbox"
        case .recentWorktreeArtifacts: return "clock.arrow.circlepath"
        case .idleProjectArtifacts: return "folder"
        case .recentProjectArtifacts: return "calendar.badge.clock"
        case .simulators: return "iphone.gen3"
        case .deviceSupport: return "cable.connector"
        case .claudeCodeVersions: return "terminal"
        case .derivedData: return "hammer"
        case .toolCaches: return "wrench.and.screwdriver"
        case .appCaches: return "square.stack.3d.up"
        case .photoPreviews: return "photo.stack"
        }
    }

    /// Opt-in: recently active work would reinstall, and previews of offline originals
    /// would turn grey until their disk comes back.
    public var isSelectedByDefault: Bool {
        switch self {
        case .recentWorktreeArtifacts, .recentProjectArtifacts, .photoPreviews: return false
        default: return true
        }
    }

    /// How long a cache must stay untouched before it is offered; `nil` outside caches.
    var cacheIdleWindow: TimeInterval? {
        switch self {
        case .deviceSupport: return 24 * 3600
        case .toolCaches, .appCaches, .photoPreviews: return 3600
        default: return nil
        }
    }
}

/// An application writing into a cache: while it runs, the cache is left alone.
public struct ClaudePurgeOwnerApp: Sendable, Equatable {
    public let name: String
    public let bundleIdentifiers: [String]

    public init(name: String, bundleIdentifiers: [String]) {
        self.name = name
        self.bundleIdentifiers = bundleIdentifiers
    }
}

/// How one target is removed.
public enum ClaudePurgeAction: Sendable, Equatable {
    /// Permanent deletion of `url`, which must stay strictly inside `root`.
    case delete(URL, within: URL)
    /// `xcrun simctl erase <udid>`: wipes a shutdown simulator's content.
    case eraseSimulator(udid: String)
    /// `xcrun simctl delete unavailable`: removes simulators whose runtime is gone.
    case deleteUnavailableSimulators
}

public struct ClaudePurgeTarget: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let category: ClaudePurgeCategory
    public let action: ClaudePurgeAction
    public let label: String
    public let sizeBytes: Int64
    /// For a cache: the application that must be closed when it is deleted.
    public let ownerApp: ClaudePurgeOwnerApp?

    public init(category: ClaudePurgeCategory, action: ClaudePurgeAction, label: String, sizeBytes: Int64, ownerApp: ClaudePurgeOwnerApp? = nil) {
        self.id = UUID()
        self.category = category
        self.action = action
        self.label = label
        self.sizeBytes = sizeBytes
        self.ownerApp = ownerApp
    }
}

/// Something the purge saw but deliberately left alone, with the reason shown to the user.
public struct ClaudePurgeSkip: Sendable, Equatable {
    public let label: String
    public let reason: String

    public init(label: String, reason: String) {
        self.label = label
        self.reason = reason
    }
}

public struct ClaudePurgePlan: Sendable, Equatable {
    /// Past this age a plan is refused: the disk may have changed since it was measured.
    public static let maximumAge: TimeInterval = 10 * 60

    public let targets: [ClaudePurgeTarget]
    public let skipped: [ClaudePurgeSkip]
    public let createdAt: Date

    public init(targets: [ClaudePurgeTarget], skipped: [ClaudePurgeSkip], createdAt: Date) {
        self.targets = targets
        self.skipped = skipped
        self.createdAt = createdAt
    }

    /// Categories that hold something, in display order.
    public var categories: [ClaudePurgeCategory] {
        ClaudePurgeCategory.allCases.filter { category in targets.contains { $0.category == category } }
    }

    public var defaultSelection: Set<ClaudePurgeCategory> {
        Set(categories.filter(\.isSelectedByDefault))
    }

    public func targets(in category: ClaudePurgeCategory) -> [ClaudePurgeTarget] {
        targets.filter { $0.category == category }
    }

    public func isExpired(at date: Date) -> Bool {
        date.timeIntervalSince(createdAt) > Self.maximumAge
    }

    public func bytes(in categories: Set<ClaudePurgeCategory>) -> Int64 {
        targets.filter { categories.contains($0.category) }.reduce(0) { $0 + $1.sizeBytes }
    }
}

public struct ClaudePurgeFailure: Sendable, Equatable {
    public let label: String
    public let message: String

    public init(label: String, message: String) {
        self.label = label
        self.message = message
    }
}

public struct ClaudePurgeResult: Sendable, Equatable {
    /// Sum of the measured sizes of every target removed without error.
    public let freedBytes: Int64
    public let removedCount: Int
    public let failures: [ClaudePurgeFailure]
    /// Change in the volume's available capacity, when it could be read before and after.
    public let volumeGainBytes: Int64?

    public init(freedBytes: Int64, removedCount: Int, failures: [ClaudePurgeFailure], volumeGainBytes: Int64?) {
        self.freedBytes = freedBytes
        self.removedCount = removedCount
        self.failures = failures
        self.volumeGainBytes = volumeGainBytes
    }
}
