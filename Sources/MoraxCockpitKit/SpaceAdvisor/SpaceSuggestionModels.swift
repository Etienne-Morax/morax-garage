import Foundation
import SwiftUI

public enum SpaceSuggestionSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case cleanupCaches = "Caches & Artefacts"
    case largeOldFiles = "Gros fichiers oubliés"
    case duplicates = "Doublons identiques"
    case aiModels = "Modèles IA"
    case unusedApps = "Applications lourdes"
    case systemExtras = "Xcode, iOS & Système"
    case aiDev = "Agents IA & dev"

    public var id: String { rawValue }

    /// Localized label; `rawValue` stays the French key persisted with cached suggestions.
    public var displayName: String {
        switch self {
        case .cleanupCaches: return String(localized: "Caches & Artefacts")
        case .largeOldFiles: return String(localized: "Gros fichiers oubliés")
        case .duplicates: return String(localized: "Doublons identiques")
        case .aiModels: return String(localized: "Modèles IA")
        case .unusedApps: return String(localized: "Applications lourdes")
        case .systemExtras: return String(localized: "Xcode, iOS & Système")
        case .aiDev: return String(localized: "Agents IA & dev")
        }
    }

    public var iconName: String {
        switch self {
        case .cleanupCaches: return "trash.fill"
        case .largeOldFiles: return "doc.badge.clock"
        case .duplicates: return "doc.on.doc.fill"
        case .aiModels: return "brain"
        case .unusedApps: return "app.badge.fill"
        case .systemExtras: return "wrench.and.screwdriver.fill"
        case .aiDev: return "cpu"
        }
    }

    public var colorHex: String {
        switch self {
        case .cleanupCaches: return "#10B981"
        case .largeOldFiles: return "#38BDF8"
        case .duplicates: return "#A855F7"
        case .aiModels: return "#14B8A6"
        case .unusedApps: return "#EC4899"
        case .systemExtras: return "#F59E0B"
        case .aiDev: return "#6366F1"
        }
    }

    public var color: Color {
        Color(hex: colorHex)
    }
}

public enum SpaceSuggestionActionKind: Codable, Sendable, Equatable {
    case trashURLs
    case openInTab(tabID: String)
    case revealInFinder
    /// Freed by the tool's own command, not moved to the Trash: never batch-selected,
    /// never recorded in the Morax Trash ledger.
    case nativeCleanup(NativeCleanupKind)
}

public struct SpaceSuggestion: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let source: SpaceSuggestionSource
    public let sizeBytes: Int64
    public let itemCount: Int
    public let riskTier: RiskTier
    public let riskReason: String
    public let impactScore: Double
    public let urls: [URL]
    public let actionKind: SpaceSuggestionActionKind
    public let targetTabID: String?
    public let lastModifiedDate: Date?

    private var _isSelected: Bool = false
    public var isSelected: Bool {
        get {
            (riskTier == .blocked || actionKind != .trashURLs) ? false : _isSelected
        }
        set {
            if riskTier != .blocked && actionKind == .trashURLs {
                _isSelected = newValue
            }
        }
    }

    public init(
        id: String,
        title: String,
        subtitle: String,
        source: SpaceSuggestionSource,
        sizeBytes: Int64,
        itemCount: Int,
        riskTier: RiskTier,
        riskReason: String,
        impactScore: Double = 0,
        urls: [URL],
        actionKind: SpaceSuggestionActionKind,
        targetTabID: String? = nil,
        lastModifiedDate: Date? = nil,
        isSelected: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.source = source
        self.sizeBytes = sizeBytes
        self.itemCount = itemCount
        self.riskTier = riskTier
        self.riskReason = riskReason
        self.impactScore = impactScore
        self.urls = urls
        self.actionKind = actionKind
        self.targetTabID = targetTabID
        self.lastModifiedDate = lastModifiedDate
        self._isSelected = isSelected && (riskTier != .blocked) && (actionKind == .trashURLs)
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    public var canTrashDirectly: Bool {
        actionKind == .trashURLs && riskTier != .blocked && !urls.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case subtitle
        case source
        case sizeBytes
        case itemCount
        case riskTier
        case riskReason
        case impactScore
        case urls
        case actionKind
        case targetTabID
        case lastModifiedDate
        case isSelected
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.subtitle = try container.decode(String.self, forKey: .subtitle)
        self.source = try container.decode(SpaceSuggestionSource.self, forKey: .source)
        self.sizeBytes = try container.decode(Int64.self, forKey: .sizeBytes)
        self.itemCount = try container.decode(Int.self, forKey: .itemCount)
        self.riskTier = try container.decode(RiskTier.self, forKey: .riskTier)
        self.riskReason = try container.decode(String.self, forKey: .riskReason)
        self.impactScore = try container.decodeIfPresent(Double.self, forKey: .impactScore) ?? 0
        self.urls = try container.decode([URL].self, forKey: .urls)
        self.actionKind = try container.decode(SpaceSuggestionActionKind.self, forKey: .actionKind)
        self.targetTabID = try container.decodeIfPresent(String.self, forKey: .targetTabID)
        self.lastModifiedDate = try container.decodeIfPresent(Date.self, forKey: .lastModifiedDate)
        let selected = try container.decodeIfPresent(Bool.self, forKey: .isSelected) ?? false
        self._isSelected = selected && (self.riskTier != .blocked) && (self.actionKind == .trashURLs)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(subtitle, forKey: .subtitle)
        try container.encode(source, forKey: .source)
        try container.encode(sizeBytes, forKey: .sizeBytes)
        try container.encode(itemCount, forKey: .itemCount)
        try container.encode(riskTier, forKey: .riskTier)
        try container.encode(riskReason, forKey: .riskReason)
        try container.encode(impactScore, forKey: .impactScore)
        try container.encode(urls, forKey: .urls)
        try container.encode(actionKind, forKey: .actionKind)
        try container.encodeIfPresent(targetTabID, forKey: .targetTabID)
        try container.encodeIfPresent(lastModifiedDate, forKey: .lastModifiedDate)
        try container.encode(isSelected, forKey: .isSelected)
    }
}

public enum UnifiedScanMode: String, CaseIterable, Identifiable, Sendable {
    case quick = "Scan Rapide"
    case full = "Scan Complet (+ Disque)"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .quick: return String(localized: "Scan Rapide")
        case .full: return String(localized: "Scan Complet (+ Disque)")
        }
    }
}

public enum StorageScanDomain: String, CaseIterable, Identifiable, Sendable {
    case cleanup = "Cleanup & Cache"
    case storageMap = "Storage Map"
    case aiModels = "Modèles IA"
    case apps = "Applications"
    case extras = "Xcode & Système"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cleanup: return String(localized: "Cleanup & Cache")
        case .storageMap: return String(localized: "Storage Map")
        case .aiModels: return String(localized: "Modèles IA")
        case .apps: return String(localized: "Applications")
        case .extras: return String(localized: "Xcode & Système")
        }
    }

    public var iconName: String {
        switch self {
        case .cleanup: return "trash.fill"
        case .storageMap: return "square.grid.3x3.square"
        case .aiModels: return "brain"
        case .apps: return "app.badge.fill"
        case .extras: return "wrench.and.screwdriver.fill"
        }
    }

    public var tabID: String? {
        switch self {
        case .cleanup: return "cleanup"
        case .storageMap: return "storageMap"
        case .aiModels: return "aiModels"
        case .apps: return "apps"
        case .extras: return nil
        }
    }
}

public enum UnifiedScanDomainStatus: Equatable, Sendable {
    case idle
    case scanning(progress: String)
    case completed(date: Date, summary: String)
    case failed(String)

    public var isScanning: Bool {
        if case .scanning = self { return true }
        return false
    }
}

public struct SpaceSavingsSummary: Equatable, Sendable {
    public let totalBytes: Int64
    public let safeBytes: Int64
    public let rebuildBytes: Int64
    public let destructiveBytes: Int64
    public let suggestionCount: Int
    /// Safe bytes the select buttons can actually pick (`canTrashDirectly`).
    public let selectableSafeBytes: Int64
    /// Rebuild-cost bytes the select buttons can actually pick.
    public let selectableRebuildBytes: Int64

    public init(
        totalBytes: Int64,
        safeBytes: Int64,
        rebuildBytes: Int64,
        destructiveBytes: Int64,
        suggestionCount: Int,
        selectableSafeBytes: Int64 = 0,
        selectableRebuildBytes: Int64 = 0
    ) {
        self.totalBytes = totalBytes
        self.safeBytes = safeBytes
        self.rebuildBytes = rebuildBytes
        self.destructiveBytes = destructiveBytes
        self.suggestionCount = suggestionCount
        self.selectableSafeBytes = selectableSafeBytes
        self.selectableRebuildBytes = selectableRebuildBytes
    }

    public static let empty = SpaceSavingsSummary(
        totalBytes: 0,
        safeBytes: 0,
        rebuildBytes: 0,
        destructiveBytes: 0,
        suggestionCount: 0
    )

    public var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    public var formattedSafe: String {
        ByteCountFormatter.string(fromByteCount: safeBytes, countStyle: .file)
    }

    public var formattedRebuild: String {
        ByteCountFormatter.string(fromByteCount: rebuildBytes, countStyle: .file)
    }

    public var formattedDestructive: String {
        ByteCountFormatter.string(fromByteCount: destructiveBytes, countStyle: .file)
    }

    public var formattedSelectableSafe: String {
        ByteCountFormatter.string(fromByteCount: selectableSafeBytes, countStyle: .file)
    }

    /// Safe plus rebuild-cost bytes the second select button picks.
    public var formattedSelectableSafeAndRebuild: String {
        ByteCountFormatter.string(fromByteCount: selectableSafeBytes + selectableRebuildBytes, countStyle: .file)
    }
}
