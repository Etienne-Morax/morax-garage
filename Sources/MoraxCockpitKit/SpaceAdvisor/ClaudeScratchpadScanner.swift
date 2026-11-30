import Foundation

/// Why a scratchpad is not offered.
public enum ScratchpadHold: String, Sendable, Equatable, CaseIterable {
    /// The process list or the session registry could not be read.
    case unknownState
    /// Its session is registered as running.
    case liveSession
    /// A process works in its project folder (a session the registry does not list).
    case projectInUse
    /// A process works inside it or holds a file open there.
    case inUse
    /// Touched within the quiet period: a session may be starting or resuming.
    case recentActivity

    var label: String {
        switch self {
        case .unknownState: return String(localized: "état des sessions illisible")
        case .liveSession: return String(localized: "session en cours")
        case .projectInUse: return String(localized: "un processus travaille dans ce projet")
        case .inUse: return String(localized: "utilisé par un processus")
        case .recentActivity: return String(localized: "activité de moins de 24 h")
        }
    }
}

/// What the scanner and the pre-trash check know about running sessions.
public struct ClaudeSessionActivity: Sendable {
    /// `nil`: unreadable, so everything counts as in use.
    public let usage: ProcessPathUsage?
    /// `nil`: unreadable, so every session counts as running.
    public let liveSessionIDs: Set<String>?

    public init(usage: ProcessPathUsage?, liveSessionIDs: Set<String>?) {
        self.usage = usage
        self.liveSessionIDs = liveSessionIDs
    }

    public static func current(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> ClaudeSessionActivity {
        ClaudeSessionActivity(
            usage: ProcessPathUsage.current(),
            liveSessionIDs: ClaudeSessionRegistry.liveSessionIDs(homeDirectory: homeDirectory)
        )
    }
}

/// Scratchpads Claude Code sessions leave in `/private/tmp/claude-<uid>/<project>/<session>`.
///
/// Dozens of sessions run on this Mac at once. A session folder is offered only when
/// everything proves it finished: its session is not registered as running, no process
/// works in its project or inside it, and nothing in it changed for a day. Anything
/// unknown keeps it blocked.
public struct ClaudeScratchpadScanner: Sendable {
    public let root: URL
    private let homeDirectory: URL

    public init(
        root: URL = AIDevSpacePaths.scratchpadRoot(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.root = root
        self.homeDirectory = homeDirectory
    }

    public func scan(activity: ClaudeSessionActivity, now: Date = Date()) -> [SpaceSuggestion] {
        var rows: [SpaceSuggestion] = []
        for project in projectFolders() {
            var free: [(URL, FolderFootprint)] = []
            var held: [(URL, FolderFootprint, ScratchpadHold)] = []
            for session in sessionFolders(in: project) {
                let footprint = FolderFootprint.measure(session)
                if let hold = Self.hold(session: session, footprint: footprint, activity: activity, now: now) {
                    held.append((session, footprint, hold))
                } else {
                    free.append((session, footprint))
                }
            }
            if let row = freeRow(project: project, sessions: free) { rows.append(row) }
            if let row = heldRow(project: project, sessions: held) { rows.append(row) }
        }
        return rows
    }

    /// Why `session` must stay, or `nil` when it is provably finished.
    public static func hold(
        session: URL,
        footprint: FolderFootprint? = nil,
        activity: ClaudeSessionActivity,
        now: Date
    ) -> ScratchpadHold? {
        guard let usage = activity.usage, let live = activity.liveSessionIDs else { return .unknownState }
        if live.contains(session.lastPathComponent.lowercased()) { return .liveSession }
        let projectKey = matchKey(session.deletingLastPathComponent().lastPathComponent)
        // A process anywhere inside the project tree counts (prefix on the loose key).
        if usage.workingDirectories.contains(where: { matchKey($0).hasPrefix(projectKey) }) {
            return .projectInUse
        }
        if usage.isInUse(artefact: session, project: session) { return .inUse }
        let newest = (footprint ?? FolderFootprint.measure(session)).newestModification ?? now
        if now.timeIntervalSince(newest) < AIDevSpaceThresholds.scratchpadQuietPeriod { return .recentActivity }
        return nil
    }

    /// Loose comparison key of a path and of a project folder name: ASCII letters and
    /// digits only. Looser than Claude Code's own encoding, so a doubt blocks rather than offers.
    static func matchKey(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }).lowercased()
    }

    /// Claude Code names a project's folder after its path, every character other than a
    /// letter, a digit or `-` turned into `-`.
    static func encodedProjectName(_ path: String) -> String {
        String(path.unicodeScalars.map { scalar -> Character in
            let isKept = (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) || scalar == "-"
            return isKept ? Character(scalar) : "-"
        }).lowercased()
    }

    // MARK: - Folders

    /// Project folders only (`-Users-…`); anything else in the root is not a session's.
    private func projectFolders() -> [URL] {
        children(of: root).filter { $0.lastPathComponent.hasPrefix("-") && FilePaths.isDirectory($0) }
    }

    /// Session folders only (named by a session id).
    private func sessionFolders(in project: URL) -> [URL] {
        children(of: project).filter { UUID(uuidString: $0.lastPathComponent) != nil && FilePaths.isDirectory($0) }
    }

    private func children(of folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().map { folder.appendingPathComponent($0) }
    }

    // MARK: - Rows

    private func freeRow(project: URL, sessions: [(URL, FolderFootprint)]) -> SpaceSuggestion? {
        let bytes = sessions.reduce(Int64(0)) { $0 + $1.1.bytes }
        guard bytes >= AIDevSpaceThresholds.minimumRowBytes else { return nil }
        let ordered = sessions.sorted { $0.1.bytes > $1.1.bytes }
        return SpaceSuggestion(
            id: "aidev_scratch_free_\(project.lastPathComponent)",
            title: String(localized: "Scratchpads Claude terminés · \(label(of: project))"),
            subtitle: String(localized: "\(sessions.count) session(s) terminée(s) • \(project.path)"),
            source: .aiDev,
            sizeBytes: bytes,
            itemCount: sessions.count,
            riskTier: .safe,
            riskReason: String(localized: "Fichiers temporaires de sessions Claude Code terminées : aucune session ni aucun processus ne les utilise, rien modifié depuis plus de 24 h. Revérifié juste avant la mise à la Corbeille."),
            urls: ordered.map { $0.0 },
            actionKind: .trashURLs,
            lastModifiedDate: sessions.compactMap(\.1.newestModification).max()
        )
    }

    private func heldRow(project: URL, sessions: [(URL, FolderFootprint, ScratchpadHold)]) -> SpaceSuggestion? {
        let bytes = sessions.reduce(Int64(0)) { $0 + $1.1.bytes }
        guard bytes >= AIDevSpaceThresholds.minimumRowBytes else { return nil }
        let reasons = ScratchpadHold.allCases.filter { hold in sessions.contains { $0.2 == hold } }
        return SpaceSuggestion(
            id: "aidev_scratch_held_\(project.lastPathComponent)",
            title: String(localized: "Scratchpads Claude protégés · \(label(of: project))"),
            subtitle: String(localized: "\(sessions.count) session(s) • \(project.path)"),
            source: .aiDev,
            sizeBytes: bytes,
            itemCount: sessions.count,
            riskTier: .blocked,
            riskReason: String(localized: "Protégé : \(reasons.map(\.label).joined(separator: ", "))."),
            urls: sessions.map { $0.0 },
            actionKind: .trashURLs,
            lastModifiedDate: sessions.compactMap(\.1.newestModification).max()
        )
    }

    /// Project path without the home folder's prefix: `Documents-Claude-Projects-morax-os`.
    private func label(of project: URL) -> String {
        let name = project.lastPathComponent
        let homePrefix = Self.encodedProjectName(homeDirectory.path)
        if name.lowercased().hasPrefix(homePrefix + "-") {
            return String(name.dropFirst(homePrefix.count + 1))
        }
        return name.lowercased() == homePrefix ? "~" : name
    }
}
