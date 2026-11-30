import Foundation

/// Scans high-impact macOS storage targets that sit outside the existing domain
/// scanners (iOS local backups, Xcode Simulator caches & DeviceSupport, Docker/OrbStack
/// VM disk images, Trash, and orphaned app folders), inspired by Mole, Pearcleaner,
/// ClearDisk, and TidyMyMac.
public struct SystemExtrasScanner: Sendable {
    public let homeDirectory: URL
    public let trashService: TrashService

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        trashService: TrashService = .shared
    ) {
        self.homeDirectory = homeDirectory
        self.trashService = trashService
    }

    /// - Parameter tools: command-line tools and services whose data is never orphaned;
    ///   `nil` reads this Mac's inventory (Homebrew, launchd, running processes).
    public func scan(
        installedApps: [AppInventoryItem],
        minimumBytes: Int64 = 50 * 1024 * 1024,
        tools: CommandLineToolInventory? = nil
    ) -> [SpaceSuggestion] {
        var results: [SpaceSuggestion] = []
        let fm = FileManager.default

        // 1. Local iOS / iPadOS Backups (sensitive — reveal in Finder only)
        let mobileSyncBackup = homeDirectory
            .appendingPathComponent("Library/Application Support/MobileSync/Backup")
        if fm.fileExists(atPath: mobileSyncBackup.path) {
            let size = measureSize(of: mobileSyncBackup, includeHidden: true)
            if size >= minimumBytes {
                results.append(SpaceSuggestion(
                    id: "extras_ios_backups",
                    title: String(localized: "Sauvegardes iOS / iPadOS locales"),
                    subtitle: mobileSyncBackup.path,
                    source: .systemExtras,
                    sizeBytes: size,
                    itemCount: immediateChildCount(at: mobileSyncBackup),
                    riskTier: .destructive,
                    riskReason: String(localized: "Sauvegardes locales d'appareils iOS/iPadOS — vérifiez dans le Finder ou Réglages iPhone avant suppression."),
                    urls: [mobileSyncBackup],
                    actionKind: .revealInFinder,
                    lastModifiedDate: modificationDate(of: mobileSyncBackup)
                ))
            }
        }

        // 2. Xcode CoreSimulator Caches (safe to trash)
        let simCaches = homeDirectory
            .appendingPathComponent("Library/Developer/CoreSimulator/Caches")
        if fm.fileExists(atPath: simCaches.path) {
            let size = measureSize(of: simCaches, includeHidden: true)
            if size >= minimumBytes && canTrashSafely(simCaches) {
                results.append(SpaceSuggestion(
                    id: "extras_xcode_sim_caches",
                    title: String(localized: "Caches Simulateurs Xcode"),
                    subtitle: simCaches.path,
                    source: .systemExtras,
                    sizeBytes: size,
                    itemCount: immediateChildCount(at: simCaches),
                    riskTier: .safe,
                    riskReason: String(localized: "Caches dyld et images temporaires des simulateurs Xcode — recréés automatiquement au besoin."),
                    urls: [simCaches],
                    actionKind: .trashURLs,
                    lastModifiedDate: modificationDate(of: simCaches)
                ))
            }
        }

        // 3. Xcode DeviceSupport (iOS & watchOS symbols — rebuildCost, safe to trash)
        let deviceSupportTargets: [(id: String, title: String, relPath: String)] = [
            ("extras_xcode_ios_devicesupport", "Xcode iOS DeviceSupport", "Library/Developer/Xcode/iOS DeviceSupport"),
            ("extras_xcode_watchos_devicesupport", "Xcode watchOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport")
        ]
        for target in deviceSupportTargets {
            let url = homeDirectory.appendingPathComponent(target.relPath)
            if fm.fileExists(atPath: url.path) {
                let size = measureSize(of: url, includeHidden: true)
                if size >= minimumBytes && canTrashSafely(url) {
                    results.append(SpaceSuggestion(
                        id: target.id,
                        title: target.title,
                        subtitle: url.path,
                        source: .systemExtras,
                        sizeBytes: size,
                        itemCount: immediateChildCount(at: url),
                        riskTier: .rebuildCost,
                        riskReason: String(localized: "Symboles de débogage pour anciens appareils — re-téléchargés automatiquement par Xcode si l'appareil est reconnecté."),
                        urls: [url],
                        actionKind: .trashURLs,
                        lastModifiedDate: modificationDate(of: url)
                    ))
                }
            }
        }

        // 4. Xcode Archives (destructive — reveal in Finder)
        let xcodeArchives = homeDirectory
            .appendingPathComponent("Library/Developer/Xcode/Archives")
        if fm.fileExists(atPath: xcodeArchives.path) {
            let size = measureSize(of: xcodeArchives, includeHidden: true)
            if size >= minimumBytes {
                results.append(SpaceSuggestion(
                    id: "extras_xcode_archives",
                    title: String(localized: "Archives Xcode (.xcarchive)"),
                    subtitle: xcodeArchives.path,
                    source: .systemExtras,
                    sizeBytes: size,
                    itemCount: immediateChildCount(at: xcodeArchives),
                    riskTier: .destructive,
                    riskReason: String(localized: "Archives d'applications publiées et dSYMs — à trier ou supprimer manuellement depuis Xcode Organizer ou le Finder."),
                    urls: [xcodeArchives],
                    actionKind: .revealInFinder,
                    lastModifiedDate: modificationDate(of: xcodeArchives)
                ))
            }
        }

        // 5. Docker / OrbStack Virtual Disk Images (rebuildCost — reveal in Finder)
        let containerDiskCandidates: [(id: String, title: String, relPaths: [String], reason: String)] = [
            (
                "extras_docker_raw",
                String(localized: "Image disque Docker (Docker.raw)"),
                ["Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"],
                String(localized: "Image virtuelle contenant vos images et volumes Docker — utilisez `docker system prune` ou Docker Desktop pour réduire sa taille.")
            ),
            (
                "extras_orbstack_disk",
                String(localized: "Image disque OrbStack (data.img)"),
                [
                    "OrbStack/data/data.img",
                    ".orbstack/data/data.img",
                    "Library/Group Containers/HUAQ24HBR6.dev.orbstack/data/data.img"
                ],
                String(localized: "Disque virtuel OrbStack — utilisez `docker system prune` ou les réglages OrbStack pour libérer les couches inutilisées.")
            )
        ]
        for candidate in containerDiskCandidates {
            if let existingURL = candidate.relPaths
                .map({ homeDirectory.appendingPathComponent($0) })
                .first(where: { fm.fileExists(atPath: $0.path) }) {
                let size = measureSize(of: existingURL, includeHidden: true)
                if size >= minimumBytes {
                    results.append(SpaceSuggestion(
                        id: candidate.id,
                        title: candidate.title,
                        subtitle: existingURL.path,
                        source: .systemExtras,
                        sizeBytes: size,
                        itemCount: 1,
                        riskTier: .rebuildCost,
                        riskReason: candidate.reason,
                        urls: [existingURL],
                        actionKind: .revealInFinder,
                        lastModifiedDate: modificationDate(of: existingURL)
                    ))
                }
            }
        }

        // 6. macOS Trash (destructive — reveal in Finder to empty). Emptying it deletes for
        // good whatever Morax moved there, sensitive items included.
        let trashURL = homeDirectory.appendingPathComponent(".Trash")
        if fm.fileExists(atPath: trashURL.path) {
            let size = measureSize(of: trashURL, includeHidden: true)
            if size >= minimumBytes {
                results.append(SpaceSuggestion(
                    id: Self.trashSuggestionID,
                    title: String(localized: "Corbeille macOS non vidée"),
                    subtitle: trashURL.path,
                    source: .systemExtras,
                    sizeBytes: size,
                    itemCount: immediateChildCount(at: trashURL),
                    riskTier: .destructive,
                    riskReason: String(localized: "Ces octets sont encore sur le disque. Vider la Corbeille les supprime définitivement : vérifiez son contenu dans le Finder avant, Morax y dépose aussi des éléments sensibles."),
                    urls: [trashURL],
                    actionKind: .revealInFinder,
                    lastModifiedDate: modificationDate(of: trashURL)
                ))
            }
        }

        // 7. Orphaned Application Data (only when installedApps inventory is available)
        if !installedApps.isEmpty {
            let orphans = scanOrphanedAppFolders(
                installedApps: installedApps,
                tools: tools ?? CommandLineToolInventory.current(homeDirectory: homeDirectory),
                minimumBytes: minimumBytes
            )
            results.append(contentsOf: orphans)
        }

        return results
    }

    // MARK: - Cached Results

    static let trashSuggestionID = "extras_macos_trash"
    static let orphanSuggestionIDPrefix = "extras_orphan_"

    /// Rows cached before orphans and the Trash were rated sensitive keep their old
    /// tier for up to 24 h; bring them in line so no select button picks them.
    public static func reclassifyCachedSuggestions(_ items: [SpaceSuggestion]) -> [SpaceSuggestion] {
        items.map { item in
            let isTrash = item.id == trashSuggestionID
            let isOrphan = item.id.hasPrefix(orphanSuggestionIDPrefix)
            guard (isTrash || isOrphan), item.riskTier != .destructive, item.riskTier != .blocked else {
                return item
            }
            return SpaceSuggestion(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                source: item.source,
                sizeBytes: item.sizeBytes,
                itemCount: item.itemCount,
                riskTier: .destructive,
                riskReason: isTrash
                    ? String(localized: "Vider la Corbeille supprime définitivement son contenu : vérifiez-le dans le Finder avant.")
                    : String(localized: "Données peut-être orphelines : vérifiez qu'aucun outil ni service ne s'en sert avant de supprimer."),
                impactScore: item.impactScore,
                urls: item.urls,
                actionKind: item.actionKind,
                targetTabID: item.targetTabID,
                lastModifiedDate: item.lastModifiedDate,
                isSelected: false
            )
        }
    }

    // MARK: - Orphaned App Leftovers

    private func scanOrphanedAppFolders(
        installedApps: [AppInventoryItem],
        tools: CommandLineToolInventory,
        minimumBytes: Int64
    ) -> [SpaceSuggestion] {
        let fm = FileManager.default
        let matcher = InstalledAppMatcher(apps: installedApps)

        let parentDirs: [(url: URL, label: String)] = [
            (homeDirectory.appendingPathComponent("Library/Application Support"), "Application Support"),
            (homeDirectory.appendingPathComponent("Library/Caches"), "Caches")
        ]

        var orphans: [SpaceSuggestion] = []
        for parent in parentDirs {
            guard fm.fileExists(atPath: parent.url.path),
                  let entries = try? fm.contentsOfDirectory(
                    at: parent.url,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                  ) else {
                continue
            }

            for entry in entries {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }

                let folderName = entry.lastPathComponent
                if matcher.isKnownOrAllowlisted(folderName: folderName) || tools.owns(folderName: folderName) {
                    continue
                }
                guard canTrashSafely(entry) else { continue }

                let size = measureSize(of: entry, includeHidden: false)
                guard size >= minimumBytes else { continue }

                let normalizedKey = "\(parent.label)_\(folderName.lowercased())"
                orphans.append(SpaceSuggestion(
                    id: "\(Self.orphanSuggestionIDPrefix)\(normalizedKey)",
                    title: String(localized: "Données orphelines : \(folderName)"),
                    subtitle: "\(parent.label) • \(entry.path)",
                    source: .systemExtras,
                    sizeBytes: size,
                    itemCount: 1,
                    // A guess, not a fact: it must never ride along with the rebuildable items.
                    riskTier: .destructive,
                    riskReason: String(localized: "Aucune application installée ni outil connu pour « \(folderName) ». Ce n'est qu'une supposition : vérifiez qu'aucun service ne s'en sert avant de supprimer."),
                    urls: [entry],
                    actionKind: .trashURLs,
                    lastModifiedDate: values?.contentModificationDate
                ))
            }
        }
        return orphans
    }

    // MARK: - Helpers

    private func canTrashSafely(_ url: URL) -> Bool {
        do {
            try SafetyGate.validateForTrash(url: url)
            return true
        } catch {
            return false
        }
    }

    private func measureSize(of url: URL, includeHidden: Bool) -> Int64 {
        if !includeHidden {
            return trashService.calculateSize(url: url)
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isDirectoryKey]
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isDirectory != true else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    private func immediateChildCount(at url: URL) -> Int {
        let contents = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return max(1, contents?.count ?? 0)
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

private struct InstalledAppMatcher {
    private let bundleIDs: Set<String>
    private let normalizedAppNames: Set<String>

    private static let exactAllowlist: Set<String> = [
        "apple", "cloudkit", "crashreporter", "google", "adobe", "microsoft", "mozilla",
        "claude", "moraxgarage", "morax garage", "homebrew", "pnpm", "npm", "yarn",
        "pip", "cargo", "mobilesync", "addressbook", "callhistorydb", "dock",
        "knowledge", "fileprovider", "syncservices", "code", "cursor", "antigravity",
        "jetbrains", "openai", "anthropic", "ollama", "huggingface",
        "icdd", "syncdefaultsd", "ubiquity", "familycircle", "passkit", "siri"
    ]

    init(apps: [AppInventoryItem]) {
        var ids = Set<String>()
        var names = Set<String>()
        for app in apps {
            if let bid = app.bundleIdentifier?.lowercased(), !bid.isEmpty {
                ids.insert(bid)
                for segment in bid.split(separator: ".") where segment.count >= 4 {
                    let s = String(segment)
                    if s != "com" && s != "org" && s != "net" && s != "app" {
                        names.insert(Self.normalize(s))
                    }
                }
            }
            let normName = Self.normalize(app.name)
            if normName.count >= 3 {
                names.insert(normName)
            }
            let bundleBase = Self.normalize(app.bundleURL.deletingPathExtension().lastPathComponent)
            if bundleBase.count >= 3 {
                names.insert(bundleBase)
            }
        }
        self.bundleIDs = ids
        self.normalizedAppNames = names
    }

    func isKnownOrAllowlisted(folderName: String) -> Bool {
        let lower = folderName.lowercased()
        if lower.hasPrefix("com.apple.") || lower.hasPrefix("group.com.apple.") {
            return true
        }
        if Self.exactAllowlist.contains(lower) {
            return true
        }
        let normFolder = Self.normalize(folderName)
        if Self.exactAllowlist.contains(normFolder) {
            return true
        }
        if bundleIDs.contains(lower) {
            return true
        }
        if normalizedAppNames.contains(normFolder) {
            return true
        }
        // Check substring match for names like "com.spotify.client" or "Spotify Helper"
        if normFolder.count >= 4 {
            for appName in normalizedAppNames where appName.count >= 4 {
                if normFolder.contains(appName) || appName.contains(normFolder) {
                    return true
                }
            }
            for bid in bundleIDs where lower.contains(bid) {
                return true
            }
        }
        return false
    }

    private static func normalize(_ value: String) -> String {
        String(value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
