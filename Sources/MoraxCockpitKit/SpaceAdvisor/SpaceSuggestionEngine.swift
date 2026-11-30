import Foundation

/// Aggregates scan snapshots from every Morax Garage storage subsystem into a
/// unified, deduplicated, safety-ranked list of space-saving recommendations.
public struct SpaceSuggestionEngine: Sendable {
    public var minCleanupGroupBytes: Int64
    public var minLargeFileBytes: Int64
    public var staleDays: Int
    public var minAIModelBytes: Int64
    public var minAppBytes: Int64
    public var maxLargeFileSuggestions: Int

    public init(
        minCleanupGroupBytes: Int64 = 25 * 1024 * 1024,
        minLargeFileBytes: Int64 = 100 * 1024 * 1024,
        staleDays: Int = 90,
        minAIModelBytes: Int64 = 500 * 1024 * 1024,
        minAppBytes: Int64 = 250 * 1024 * 1024,
        maxLargeFileSuggestions: Int = 20
    ) {
        self.minCleanupGroupBytes = minCleanupGroupBytes
        self.minLargeFileBytes = minLargeFileBytes
        self.staleDays = staleDays
        self.minAIModelBytes = minAIModelBytes
        self.minAppBytes = minAppBytes
        self.maxLargeFileSuggestions = maxLargeFileSuggestions
    }

    public func buildSuggestions(
        cleanupSnapshots: [String: CachedScanStore<FileItem>.Snapshot],
        storageRoot: StorageNode?,
        aiModels: [AIModelItem],
        apps: [AppInventoryItem],
        extras: [SpaceSuggestion],
        duplicates: [SpaceSuggestion] = [],
        now: Date = Date()
    ) -> [SpaceSuggestion] {
        var suggestions: [SpaceSuggestion] = []

        // 1. Cleanup & Cache groups (deduplicated across concrete scanners). A package
        // manager's cache is freed by its own command: its Trash-based rows are dropped.
        let nativeFolders = Self.normalizedPathSet(from: Set(
            extras.filter { if case .nativeCleanup = $0.actionKind { return true } else { return false } }
                .flatMap(\.urls)
                .map(\.standardizedFileURL)
        ))
        let (cleanupSuggestions, cleanupCoveredURLs) = buildCleanupSuggestions(
            from: cleanupSnapshots,
            supersededPaths: nativeFolders
        )
        suggestions.append(contentsOf: cleanupSuggestions)

        let cleanupCoveredPaths = Self.normalizedPathSet(from: cleanupCoveredURLs)

        // 2. Confirmed SHA-256 Duplicates (excluding anything already covered by Cleanup)
        var duplicateURLs = Set<URL>()
        var seenIDs = Set(suggestions.map(\.id))
        for duplicate in duplicates {
            guard !seenIDs.contains(duplicate.id) else { continue }
            if !duplicate.urls.isEmpty && duplicate.urls.allSatisfy({ overlaps($0, with: cleanupCoveredPaths) }) {
                continue
            }
            seenIDs.insert(duplicate.id)
            duplicateURLs.formUnion(duplicate.urls.map(\.standardizedFileURL))
            suggestions.append(withImpactScore(duplicate))
        }

        // 3. Large & Old Files from Storage Map tree (excluding Cleanup & Duplicate targets)
        if let storageRoot {
            // AI and dev rows (scratchpads, Codex, VM bundles), blocked ones included, are
            // never offered again file by file.
            let aiDevURLs = Set(extras.filter { $0.source == .aiDev }.flatMap(\.urls).map(\.standardizedFileURL))
            let excludedPaths = cleanupCoveredPaths
                .union(Self.normalizedPathSet(from: duplicateURLs))
                .union(Self.normalizedPathSet(from: aiDevURLs))
            let largeFileSuggestions = buildLargeFileSuggestions(
                from: storageRoot,
                excludingPaths: excludedPaths,
                now: now
            )
            suggestions.append(contentsOf: largeFileSuggestions)
        }

        // 4. Local AI Models (reclaimable bytes only, excluding shared layers)
        let aiSuggestions = buildAIModelSuggestions(from: aiModels, now: now)
        suggestions.append(contentsOf: aiSuggestions)

        // 5. Heavy / Unused Applications
        let appSuggestions = buildAppSuggestions(from: apps, now: now)
        suggestions.append(contentsOf: appSuggestions)

        // 6. System Extras (excluding duplicates already covered by Cleanup)
        seenIDs.formUnion(suggestions.map(\.id))
        for extra in extras {
            guard !seenIDs.contains(extra.id) else { continue }
            if extra.actionKind == .trashURLs,
               !extra.urls.isEmpty,
               extra.urls.allSatisfy({ overlaps($0, with: cleanupCoveredPaths) }) {
                continue
            }
            seenIDs.insert(extra.id)
            suggestions.append(withImpactScore(extra))
        }

        return suggestions.sorted { lhs, rhs in
            if lhs.impactScore != rhs.impactScore {
                return lhs.impactScore > rhs.impactScore
            }
            if lhs.sizeBytes != rhs.sizeBytes {
                return lhs.sizeBytes > rhs.sizeBytes
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    public static func summarize(_ suggestions: [SpaceSuggestion]) -> SpaceSavingsSummary {
        var total: Int64 = 0
        var safe: Int64 = 0
        var rebuild: Int64 = 0
        var destructive: Int64 = 0
        var selectableSafe: Int64 = 0
        var selectableRebuild: Int64 = 0

        for suggestion in suggestions {
            // `pnpm store prune`, `uv cache prune`, `docker builder prune` free an unknown
            // part of what they show: never counted in the totals.
            if case .nativeCleanup(let kind) = suggestion.actionKind, kind.sizeIsUpperBound { continue }
            if suggestion.canTrashDirectly {
                if suggestion.riskTier == .safe { selectableSafe += suggestion.sizeBytes }
                if suggestion.riskTier == .rebuildCost { selectableRebuild += suggestion.sizeBytes }
            }
            switch suggestion.riskTier {
            case .safe:
                safe += suggestion.sizeBytes
                total += suggestion.sizeBytes
            case .rebuildCost:
                rebuild += suggestion.sizeBytes
                total += suggestion.sizeBytes
            case .destructive:
                destructive += suggestion.sizeBytes
                total += suggestion.sizeBytes
            case .blocked:
                break
            }
        }

        return SpaceSavingsSummary(
            totalBytes: total,
            safeBytes: safe,
            rebuildBytes: rebuild,
            destructiveBytes: destructive,
            suggestionCount: suggestions.count,
            selectableSafeBytes: selectableSafe,
            selectableRebuildBytes: selectableRebuild
        )
    }

    /// `suggestions` with exactly the ones the app can trash in `tiers` selected.
    /// Reveal-only and open-in-tab rows (the Trash, apps, AI models) are never selected.
    public static func selecting(_ suggestions: [SpaceSuggestion], tiers: Set<RiskTier>) -> [SpaceSuggestion] {
        suggestions.map { suggestion in
            var updated = suggestion
            updated.isSelected = suggestion.canTrashDirectly && tiers.contains(suggestion.riskTier)
            return updated
        }
    }

    // MARK: - Domain Builders

    private func buildCleanupSuggestions(
        from cleanupSnapshots: [String: CachedScanStore<FileItem>.Snapshot],
        supersededPaths: Set<String> = []
    ) -> ([SpaceSuggestion], Set<URL>) {
        var rawItems: [FileItem] = []
        let concreteSnaps = ScannerType.concreteScanners.compactMap { cleanupSnapshots[$0.id] }
        if !concreteSnaps.isEmpty {
            for snap in concreteSnaps {
                rawItems.append(contentsOf: snap.items)
            }
        } else if let allSnap = cleanupSnapshots[ScannerType.all.id] {
            rawItems.append(contentsOf: allSnap.items)
        }

        // A path one scanner blocked (in use, protected) stays blocked even when another
        // scanner reports it, or something inside it, without that knowledge.
        let blockedPaths = rawItems
            .filter { $0.riskTier == .blocked }
            .map { Self.normalizedPath($0.url.standardizedFileURL.path) }

        var seenURLs = Set<URL>()
        var grouped: [CleanupCategory: [FileItem]] = [:]

        for item in rawItems {
            guard item.riskTier != .blocked else { continue }
            let stdURL = item.url.standardizedFileURL
            let path = Self.normalizedPath(stdURL.path)
            guard !blockedPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { continue }
            guard !supersededPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }) else {
                continue
            }
            guard seenURLs.insert(stdURL).inserted else { continue }
            guard (try? SafetyGate.validateForTrash(url: stdURL)) != nil else { continue }
            grouped[item.category, default: []].append(item)
        }

        var suggestions: [SpaceSuggestion] = []
        var coveredURLs = Set<URL>()

        for (category, items) in grouped {
            let totalSize = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
            guard totalSize >= minCleanupGroupBytes else { continue }

            let sortedBySize = items.sorted { $0.sizeBytes > $1.sizeBytes }
            let urls = sortedBySize.map { $0.url.standardizedFileURL }
            coveredURLs.formUnion(urls)

            let highestRisk = items.map(\.riskTier).max() ?? category.defaultTier
            let latestMod = items.map(\.modifiedDate).max()
            let sampleNames = sortedBySize.prefix(3).map(\.name).joined(separator: ", ")
            let subtitle = items.count == 1
                ? sortedBySize[0].path
                : String(localized: "\(items.count) éléments (\(sampleNames)\(items.count > 3 ? "…" : ""))")

            let suggestion = SpaceSuggestion(
                id: "cleanup_\(category.id)",
                title: category.rawValue,
                subtitle: subtitle,
                source: .cleanupCaches,
                sizeBytes: totalSize,
                itemCount: items.count,
                riskTier: highestRisk,
                riskReason: category.defaultRiskReason,
                urls: urls,
                actionKind: .trashURLs,
                targetTabID: "cleanup",
                lastModifiedDate: latestMod
            )
            suggestions.append(withImpactScore(suggestion))
        }

        return (suggestions, coveredURLs)
    }

    private func buildLargeFileSuggestions(
        from rootNode: StorageNode,
        excludingPaths coveredPaths: Set<String>,
        now: Date
    ) -> [SpaceSuggestion] {
        let homeLibrary = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library")
            .standardizedFileURL.path
        let homeTrash = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash")
            .standardizedFileURL.path

        var stack: [StorageNode] = [rootNode]
        var candidates: [(node: StorageNode, size: Int64, ageDays: Int, isStale: Bool)] = []
        let calendar = Calendar.current

        while let node = stack.popLast() {
            if node.isAggregate || node.isCloudPlaceholder || node.isSymlink {
                continue
            }

            if node.isDirectory {
                // Packages (.app, etc.) are covered by Applications inventory
                if node.isPackage {
                    continue
                }
                let path = Self.normalizedPath(node.url.path)
                if shouldSkipDirectoryPath(path, homeLibrary: homeLibrary, homeTrash: homeTrash) {
                    continue
                }
                if isPathCovered(path, by: coveredPaths) {
                    continue
                }
                for child in node.children {
                    stack.append(child)
                }
            } else {
                let size = node.allocatedSizeBytes
                guard size >= minLargeFileBytes else { continue }
                let stdURL = node.url.standardizedFileURL
                let path = Self.normalizedPath(stdURL.path)
                guard !isPathCovered(path, by: coveredPaths) else { continue }
                guard (try? SafetyGate.validateForTrash(url: stdURL)) != nil else { continue }

                let ageDays = max(0, calendar.dateComponents([.day], from: node.modifiedDate, to: now).day ?? 0)
                let isStale = ageDays >= staleDays
                candidates.append((node: node, size: size, ageDays: ageDays, isStale: isStale))
            }
        }

        let prioritized = candidates.sorted { lhs, rhs in
            if lhs.isStale != rhs.isStale {
                return lhs.isStale && !rhs.isStale
            }
            return lhs.size > rhs.size
        }.prefix(maxLargeFileSuggestions)

        let archiveExts: Set<String> = ["dmg", "pkg", "iso"]

        return prioritized.map { entry in
            let node = entry.node
            let ext = node.fileExtension.lowercased()
            let isCloud = SafetyGate.isCloudSynced(url: node.url)
            let tier: RiskTier
            let reason: String

            if isCloud {
                tier = .destructive
                reason = String(localized: "Fichier synchronisé iCloud Drive — le mettre à la Corbeille le supprime sur tous vos appareils.")
            } else if archiveExts.contains(ext) && InstallerScanner.wasDownloaded(node.url) {
                tier = .rebuildCost
                reason = String(localized: "Installeur ou image disque téléchargé — peut être re-téléchargé si nécessaire.")
            } else if archiveExts.contains(ext) {
                tier = .destructive
                reason = String(localized: "Image disque ou paquet créé sur ce Mac (sauvegarde, volume chiffré…) — aucun téléchargement pour le remplacer.")
            } else {
                tier = .destructive
                reason = String(localized: "Fichier personnel volumineux — aucun cache ne le régénérera après vidage de la Corbeille.")
            }

            let ageLabel: String
            if entry.ageDays >= 365 {
                let years = entry.ageDays / 365
                ageLabel = years > 1
                    ? String(localized: "Inutilisé depuis \(years) ans")
                    : String(localized: "Inutilisé depuis \(years) an")
            } else if entry.isStale {
                let months = max(1, entry.ageDays / 30)
                ageLabel = String(localized: "Modifié il y a \(months) mois")
            } else {
                ageLabel = String(localized: "Fichier volumineux")
            }

            let parentPath = node.url.deletingLastPathComponent().path
            let suggestion = SpaceSuggestion(
                id: "large_\(node.url.standardizedFileURL.path)",
                title: node.name,
                subtitle: "\(ageLabel) • \(parentPath)",
                source: .largeOldFiles,
                sizeBytes: entry.size,
                itemCount: 1,
                riskTier: tier,
                riskReason: reason,
                urls: [node.url.standardizedFileURL],
                actionKind: .trashURLs,
                targetTabID: "storageMap",
                lastModifiedDate: node.modifiedDate
            )
            return withImpactScore(suggestion)
        }
    }

    private func buildAIModelSuggestions(from models: [AIModelItem], now: Date) -> [SpaceSuggestion] {
        models
            .filter { $0.reclaimableBytes >= minAIModelBytes }
            .sorted { $0.reclaimableBytes > $1.reclaimableBytes }
            .map { model in
                var subtitle = model.provider.displayName + (model.sharesLayers ? String(localized: " • couches partagées exclues") : "")
                if model.provider == .huggingFace {
                    subtitle += String(localized: " • dernier accès connu : \(AIDevAge.label(since: model.lastAccessDate ?? model.modifiedDate, now: now))")
                }
                let suggestion = SpaceSuggestion(
                    id: "ai_\(model.id)",
                    title: String(localized: "Modèle IA : \(model.name)"),
                    subtitle: subtitle,
                    source: .aiModels,
                    sizeBytes: model.reclaimableBytes,
                    itemCount: 1,
                    riskTier: .rebuildCost,
                    riskReason: model.provider.removalDescription,
                    urls: model.paths,
                    actionKind: .openInTab(tabID: "aiModels"),
                    targetTabID: "aiModels",
                    lastModifiedDate: model.modifiedDate
                )
                return withImpactScore(suggestion)
            }
    }

    private func buildAppSuggestions(from apps: [AppInventoryItem], now: Date) -> [SpaceSuggestion] {
        let calendar = Calendar.current
        return apps
            .filter { app in
                guard !app.bundleURL.path.hasPrefix("/System/") else { return false }
                guard app.sizeBytes >= minAppBytes else { return false }
                if let lastUsed = app.lastUsedDate {
                    let ageDays = calendar.dateComponents([.day], from: lastUsed, to: now).day ?? 0
                    if ageDays >= staleDays { return true }
                }
                return app.sizeBytes >= 1_000_000_000
            }
            .sorted { $0.sizeBytes > $1.sizeBytes }
            .map { app in
                let ageInfo: String
                if let lastUsed = app.lastUsedDate {
                    let days = max(0, calendar.dateComponents([.day], from: lastUsed, to: now).day ?? 0)
                    if days >= staleDays {
                        ageInfo = String(localized: "Modifiée il y a \(max(1, days / 30)) mois")
                    } else {
                        ageInfo = String(localized: "Application volumineuse")
                    }
                } else {
                    ageInfo = String(localized: "Application volumineuse")
                }

                let suggestion = SpaceSuggestion(
                    id: "app_\(app.id)",
                    title: String(localized: "Application : \(app.name)"),
                    subtitle: "\(ageInfo) • \(app.bundleURL.path)",
                    source: .unusedApps,
                    sizeBytes: app.sizeBytes,
                    itemCount: 1,
                    riskTier: .rebuildCost,
                    riskReason: String(localized: "Ouvrir dans l'onglet Applications pour désinstaller proprement avec Pearcleaner et supprimer les restes."),
                    urls: [app.bundleURL],
                    actionKind: .openInTab(tabID: "apps"),
                    targetTabID: "apps",
                    lastModifiedDate: app.lastUsedDate
                )
                return withImpactScore(suggestion)
            }
    }

    // MARK: - Scoring & Path Helpers

    private func withImpactScore(_ suggestion: SpaceSuggestion) -> SpaceSuggestion {
        let weight: Double
        switch suggestion.riskTier {
        case .safe: weight = 1.5
        case .rebuildCost: weight = 1.0
        case .destructive: weight = 0.55
        case .blocked: weight = 0.0
        }
        let score = (Double(suggestion.sizeBytes) / 1_073_741_824.0) * weight
        return SpaceSuggestion(
            id: suggestion.id,
            title: suggestion.title,
            subtitle: suggestion.subtitle,
            source: suggestion.source,
            sizeBytes: suggestion.sizeBytes,
            itemCount: suggestion.itemCount,
            riskTier: suggestion.riskTier,
            riskReason: suggestion.riskReason,
            impactScore: score,
            urls: suggestion.urls,
            actionKind: suggestion.actionKind,
            targetTabID: suggestion.targetTabID,
            lastModifiedDate: suggestion.lastModifiedDate,
            isSelected: suggestion.isSelected
        )
    }

    private func shouldSkipDirectoryPath(_ path: String, homeLibrary: String, homeTrash: String) -> Bool {
        if path == "/System" || path.hasPrefix("/System/") { return true }
        if path == "/Library" || path.hasPrefix("/Library/") { return true }
        if path == "/Applications" || path.hasPrefix("/Applications/") { return true }
        if path == homeLibrary || path.hasPrefix(homeLibrary + "/") { return true }
        if path == homeTrash || path.hasPrefix(homeTrash + "/") { return true }
        return false
    }

    private static func normalizedPath(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    private static func normalizedPathSet(from urls: Set<URL>) -> Set<String> {
        var paths = Set<String>(minimumCapacity: urls.count)
        for url in urls {
            paths.insert(normalizedPath(url.path))
        }
        return paths
    }

    /// O(depth) ancestor check against pre-normalized covered paths.
    private func isPathCovered(_ path: String, by coveredPaths: Set<String>) -> Bool {
        guard !coveredPaths.isEmpty else { return false }
        if coveredPaths.contains(path) { return true }
        var idx = path.endIndex
        while let slash = path[..<idx].lastIndex(of: "/") {
            if slash == path.startIndex { break }
            let ancestor = String(path[..<slash])
            if coveredPaths.contains(ancestor) {
                return true
            }
            idx = slash
        }
        return false
    }

    private func overlaps(_ url: URL, with coveredPaths: Set<String>) -> Bool {
        guard !coveredPaths.isEmpty else { return false }
        let path = Self.normalizedPath(url.standardizedFileURL.path)
        if isPathCovered(path, by: coveredPaths) { return true }
        let prefix = path + "/"
        for coveredPath in coveredPaths {
            if coveredPath.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }
}
