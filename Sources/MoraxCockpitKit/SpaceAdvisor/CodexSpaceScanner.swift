import Foundation

/// Old Codex sessions and worktrees in `~/.codex`.
///
/// Only `sessions/` and `worktrees/` are looked at: the configuration, the auth files
/// and the SQLite state Codex keeps open are never offered. Anything touched within the
/// age window is left alone.
public struct CodexSpaceScanner: Sendable {
    public let codexHome: URL
    private let worktreeState: (@Sendable (URL) -> WorktreeWorkState)?

    /// - Parameter worktreeState: what git says a worktree holds; `nil` asks git, with the
    ///   working directories of the scan's process snapshot.
    public init(
        codexHome: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(AIDevSpacePaths.codexHome),
        worktreeState: (@Sendable (URL) -> WorktreeWorkState)? = nil
    ) {
        self.codexHome = codexHome
        self.worktreeState = worktreeState
    }

    public func scan(usage: ProcessPathUsage?, now: Date = Date()) -> [SpaceSuggestion] {
        sessionRows(usage: usage, now: now) + worktreeRows(usage: usage, now: now)
    }

    // MARK: - Sessions

    private func sessionRows(usage: ProcessPathUsage?, now: Date) -> [SpaceSuggestion] {
        var free: [String: [(URL, FolderFootprint)]] = [:]
        var held: [String: [(URL, FolderFootprint)]] = [:]
        let sessions = codexHome.appendingPathComponent(AIDevSpacePaths.codexSessions)
        for year in folders(in: sessions) {
            for month in folders(in: year) {
                let key = "\(year.lastPathComponent)-\(month.lastPathComponent)"
                for day in folders(in: month) {
                    let footprint = FolderFootprint.measure(day)
                    let newest = footprint.newestModification ?? now
                    guard now.timeIntervalSince(newest) >= AIDevSpaceThresholds.codexAgeWindow else { continue }
                    if let usage, !usage.isInUse(artefact: day, project: day) {
                        free[key, default: []].append((day, footprint))
                    } else {
                        held[key, default: []].append((day, footprint))
                    }
                }
            }
        }
        let freeRows = free.keys.sorted().compactMap { month in
            sessionRow(month: month, days: free[month] ?? [], isHeld: false)
        }
        let heldRows = held.keys.sorted().compactMap { month in
            sessionRow(month: month, days: held[month] ?? [], isHeld: true)
        }
        return freeRows + heldRows
    }

    private func sessionRow(month: String, days: [(URL, FolderFootprint)], isHeld: Bool) -> SpaceSuggestion? {
        let bytes = days.reduce(Int64(0)) { $0 + $1.1.bytes }
        guard bytes >= AIDevSpaceThresholds.minimumRowBytes else { return nil }
        return SpaceSuggestion(
            id: "aidev_codex_sessions_\(isHeld ? "held" : "free")_\(month)",
            title: String(localized: "Sessions Codex de \(month)"),
            subtitle: String(localized: "\(days.count) jour(s) de transcriptions • \(codexHome.appendingPathComponent(AIDevSpacePaths.codexSessions).path)"),
            source: .aiDev,
            sizeBytes: bytes,
            itemCount: days.count,
            riskTier: isHeld ? .blocked : .destructive,
            riskReason: isHeld
                ? String(localized: "Protégé : un processus (Codex) utilise ces transcriptions.")
                : String(localized: "Historique des conversations Codex de plus de 7 jours : supprimé, il ne se reconstruit pas et ces sessions ne pourront plus être reprises."),
            urls: days.sorted { $0.0.path < $1.0.path }.map { $0.0 },
            actionKind: .trashURLs,
            lastModifiedDate: days.compactMap(\.1.newestModification).max()
        )
    }

    // MARK: - Worktrees

    private func worktreeRows(usage: ProcessPathUsage?, now: Date) -> [SpaceSuggestion] {
        let inspector = GitWorktreeWorkInspector(workingDirectories: usage?.workingDirectories ?? [])
        let inspect = worktreeState ?? { inspector.state(of: $0) }
        return folders(in: codexHome.appendingPathComponent(AIDevSpacePaths.codexWorktrees)).compactMap { container in
            let footprint = FolderFootprint.measure(container)
            guard footprint.bytes >= AIDevSpaceThresholds.minimumRowBytes else { return nil }
            let (tier, reason) = risk(of: container, footprint: footprint, usage: usage, now: now, inspect: inspect)
            return SpaceSuggestion(
                id: "aidev_codex_worktree_\(container.lastPathComponent)",
                title: "Worktree Codex · \(container.lastPathComponent)",
                subtitle: container.path,
                source: .aiDev,
                sizeBytes: footprint.bytes,
                itemCount: 1,
                riskTier: tier,
                riskReason: reason,
                urls: [container],
                actionKind: .trashURLs,
                lastModifiedDate: footprint.newestModification
            )
        }
    }

    private func risk(
        of container: URL,
        footprint: FolderFootprint,
        usage: ProcessPathUsage?,
        now: Date,
        inspect: (URL) -> WorktreeWorkState
    ) -> (RiskTier, String) {
        guard let usage else { return (.blocked, String(localized: "Protégé : la liste des processus est illisible.")) }
        if usage.isInUse(artefact: container, project: container) {
            return (.blocked, String(localized: "Protégé : un processus travaille dans ce worktree."))
        }
        let newest = footprint.newestModification ?? now
        if now.timeIntervalSince(newest) < AIDevSpaceThresholds.codexAgeWindow {
            return (.blocked, String(localized: "Protégé : modifié il y a moins de 7 jours."))
        }
        let repositories = folders(in: container).filter {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(".git").path)
        }
        let state = repositories.map(inspect).max(by: { Self.severity($0) < Self.severity($1) }) ?? .unreadable
        return Self.risk(of: state)
    }

    /// Lot 1's rule for agent worktrees: live or unsaved work is blocked, the rest is
    /// sensitive (deleting the folder leaves git to prune it).
    static func risk(of state: WorktreeWorkState) -> (RiskTier, String) {
        switch state {
        case .inUse:
            return (.blocked, String(localized: "Protégé : un processus travaille dans ce worktree."))
        case .uncommittedChanges:
            return (.blocked, String(localized: "Protégé : modifications non commitées, elles seraient perdues."))
        case .unpushedCommits(let count):
            return (.destructive, String(localized: "\(count) commit(s) sur aucun remote : ils restent dans le dépôt, mais sans sauvegarde."))
        case .saved:
            return (.destructive, String(localized: "Worktree Codex inactif depuis plus de 7 jours, travail commité et poussé."))
        case .unreadable:
            return (.destructive, String(localized: "git ne peut pas lire ce worktree : son contenu n'est pas vérifié."))
        }
    }

    static func severity(_ state: WorktreeWorkState) -> Int {
        switch state {
        case .saved: return 0
        case .unreadable: return 1
        case .unpushedCommits: return 2
        case .uncommittedChanges: return 3
        case .inUse: return 4
        }
    }

    private func folders(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted()
            .filter { !$0.hasPrefix(".") }
            .map { folder.appendingPathComponent($0) }
            .filter(FilePaths.isDirectory)
    }
}
