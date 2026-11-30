import Foundation

extension ClaudeSpacePurgeService {
    /// Caches the locator found, minus those that must stay for now (with the reason).
    static func cacheDeletions(
        in environment: ClaudePurgeEnvironment,
        executables: Set<String>?,
        now: Date
    ) -> (deletions: [PendingDeletion], skips: [ClaudePurgeSkip]) {
        guard let locator = environment.cacheLocator else { return ([], []) }
        var deletions: [PendingDeletion] = []
        var skips: [ClaudePurgeSkip] = []
        for candidate in locator.candidates() {
            if let reason = cacheRefusal(candidate.url, category: candidate.category, ownerApp: candidate.ownerApp,
                                         environment: environment, executables: executables, now: now) {
                skips.append(ClaudePurgeSkip(label: candidate.label, reason: reason))
                continue
            }
            deletions.append(PendingDeletion(category: candidate.category, url: candidate.url, root: candidate.root,
                                             label: candidate.label, ownerApp: candidate.ownerApp))
        }
        return (deletions, skips)
    }

    /// Why a cache must stay right now, or `nil` when it may go: its app is open, a
    /// program runs from it (uvx tools, Playwright browsers), or it was written recently.
    static func cacheRefusal(
        _ url: URL,
        category: ClaudePurgeCategory,
        ownerApp: ClaudePurgeOwnerApp?,
        environment: ClaudePurgeEnvironment,
        executables: Set<String>?,
        now: Date
    ) -> String? {
        if let ownerApp, environment.runningApps.isRunning(bundleIdentifiers: ownerApp.bundleIdentifiers, names: [ownerApp.name]) {
            return String(localized: "\(ownerApp.name) est ouvert : quittez-le pour vider ce cache.")
        }
        guard let executables else { return String(localized: "Processus en cours illisibles : laissé en place.") }
        if isExecuted(url, by: executables) {
            return String(localized: "Un programme s'exécute depuis ce dossier.")
        }
        let idleWindow = category.cacheIdleWindow ?? 0
        if StaleEntriesLocator.hasActivity(in: url, since: now.addingTimeInterval(-idleWindow)) {
            return idleWindow >= 24 * 3600
                ? String(localized: "Utilisé ces dernières 24 h : laissé en place.")
                : String(localized: "Utilisé dans l'heure : laissé en place.")
        }
        return nil
    }
}
