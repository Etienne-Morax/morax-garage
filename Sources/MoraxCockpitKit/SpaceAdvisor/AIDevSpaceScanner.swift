import Foundation

/// The AI and developer categories of Gain d'espace: Claude Code scratchpads, old Codex
/// sessions and worktrees, Claude's VM bundles, and the caches freed by their own tools.
/// Run off the main thread with the other extras; results are cached with them.
public struct AIDevSpaceScanner: Sendable {
    private let homeDirectory: URL
    private let scratchpads: ClaudeScratchpadScanner
    private let codex: CodexSpaceScanner
    private let nativeCaches: NativeCacheScanner
    private let activity: @Sendable () -> ClaudeSessionActivity

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        scratchpadRoot: URL = AIDevSpacePaths.scratchpadRoot(),
        runner: any SpaceCommandRunning = SystemSpaceCommandRunner(),
        worktreeState: (@Sendable (URL) -> WorktreeWorkState)? = nil,
        activity: (@Sendable () -> ClaudeSessionActivity)? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.scratchpads = ClaudeScratchpadScanner(root: scratchpadRoot, homeDirectory: homeDirectory)
        self.codex = CodexSpaceScanner(
            codexHome: homeDirectory.appendingPathComponent(AIDevSpacePaths.codexHome),
            worktreeState: worktreeState
        )
        self.nativeCaches = NativeCacheScanner(runner: runner)
        self.activity = activity ?? { ClaudeSessionActivity.current(homeDirectory: homeDirectory) }
    }

    public func scan(now: Date = Date()) -> [SpaceSuggestion] {
        let snapshot = activity()
        return scratchpads.scan(activity: snapshot, now: now)
            + codex.scan(usage: snapshot.usage, now: now)
            + vmBundleRows(usage: snapshot.usage)
            + nativeCaches.scan()
    }

    /// Claude desktop's VM bundles: shown with their size, never batch-selected and never
    /// deleted from here (whether to drop them is still an open decision). Blocked in use.
    func vmBundleRows(usage: ProcessPathUsage?) -> [SpaceSuggestion] {
        let folder = homeDirectory.appendingPathComponent(AIDevSpacePaths.claudeVMBundles)
        guard FilePaths.isDirectory(folder) else { return [] }
        let footprint = FolderFootprint.measure(folder)
        guard footprint.bytes >= AIDevSpaceThresholds.minimumRowBytes else { return [] }
        let isInUse = usage?.isInUse(artefact: folder, project: folder) ?? true
        return [SpaceSuggestion(
            id: "aidev_claude_vm_bundles",
            title: String(localized: "Machines virtuelles Claude (vm_bundles)"),
            subtitle: folder.path,
            source: .aiDev,
            sizeBytes: footprint.bytes,
            itemCount: 1,
            riskTier: isInUse ? .blocked : .destructive,
            riskReason: isInUse
                ? String(localized: "Protégé : Claude utilise cette machine virtuelle en ce moment.")
                : String(localized: "Machine virtuelle de Claude (Cowork). Elle se retélécharge, mais la supprimer reste à décider : à examiner dans le Finder."),
            urls: [folder],
            actionKind: .revealInFinder,
            lastModifiedDate: footprint.newestModification
        )]
    }
}

/// Re-checks, right before the Trash, the rows that depend on running sessions: the scan
/// is cached, and a session may have started or resumed since.
public struct AIDevTrashRevalidator: Sendable {
    private let scratchpadRoot: URL
    private let codexHome: URL

    public init(
        scratchpadRoot: URL = AIDevSpacePaths.scratchpadRoot(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.scratchpadRoot = scratchpadRoot
        self.codexHome = homeDirectory.appendingPathComponent(AIDevSpacePaths.codexHome)
    }

    /// `urls` split into those still free to trash and those to leave. URLs outside the
    /// scratchpad and Codex folders pass through unchanged.
    public func partition(
        _ urls: [URL],
        activity: ClaudeSessionActivity,
        now: Date = Date()
    ) -> (kept: [URL], held: [URL]) {
        var kept: [URL] = []
        var held: [URL] = []
        for url in urls {
            if isInside(url, scratchpadRoot) {
                let hold = ClaudeScratchpadScanner.hold(session: url, activity: activity, now: now)
                if hold == nil { kept.append(url) } else { held.append(url) }
            } else if isInside(url, codexHome) {
                let newest = FolderFootprint.measure(url).newestModification ?? now
                let isQuiet = now.timeIntervalSince(newest) >= AIDevSpaceThresholds.codexAgeWindow
                let free = isQuiet && (activity.usage.map { !$0.isInUse(artefact: url, project: url) } ?? false)
                if free { kept.append(url) } else { held.append(url) }
            } else {
                kept.append(url)
            }
        }
        return (kept, held)
    }

    private func isInside(_ url: URL, _ folder: URL) -> Bool {
        let path = FilePaths.comparable(FilePaths.canonical(url))
        let root = FilePaths.comparable(FilePaths.canonical(folder))
        return FilePaths.isSameOrInside(path, root) && path != root
    }
}
