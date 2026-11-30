import Foundation

/// Where the purge looks and what it may call; the live value points at this Mac.
public struct ClaudePurgeEnvironment: Sendable {
    public var worktreeLocator: ClaudeWorktreeLocator
    public var workingDirectories: any WorkingDirectoryProbing
    public var simulators: any SimulatorControlling
    public var claudeVersions: ClaudeCodeVersionsLocator
    public var derivedDataDirectory: URL
    public var operationLog: OperationLog
    public var now: @Sendable () -> Date
    public var artifactFinder = BuildArtifactFinder()
    public var diskUsage = DiskUsageMeter()
    /// A folder or file freeing less than this is not worth deleting (a pnpm `node_modules`
    /// made of store clones frees almost nothing).
    public var minimumFreeableBytes: Int64 = 1_000_000
    /// Claude Code's transcript folders (`~/.claude/projects`); `nil` ignores conversations.
    public var claudeProjectsDirectory: URL?
    /// Folders whose git work trees get their ignored build output offered; empty skips projects.
    public var projectRoots: [URL] = []
    /// Device symbols, tool, app and photo caches; `nil` offers none.
    public var cacheLocator: CacheTargetLocator?
    public var runningApps: any RunningAppChecking = DefaultRunningAppChecker()

    public static var live: ClaudePurgeEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var environment = ClaudePurgeEnvironment(
            worktreeLocator: ClaudeWorktreeLocator(),
            workingDirectories: ProcessWorkingDirectoryProbe(),
            simulators: SimctlSimulatorControl(),
            claudeVersions: .standard,
            derivedDataDirectory: home.appendingPathComponent("Library/Developer/Xcode/DerivedData"),
            operationLog: .shared,
            now: { Date() }
        )
        environment.claudeProjectsDirectory = home.appendingPathComponent(".claude/projects")
        environment.projectRoots = DevArtefactScanner.defaultProjectRoots
        environment.cacheLocator = CacheTargetLocator(home: home)
        return environment
    }
}

/// Plans and runs the « Libérer l'espace » purge: what Claude Code sessions leave behind,
/// the build output of idle projects, and caches their tools and apps refill.
///
/// `makePlan` only reads: it lists targets with their measured size and what it skipped.
/// `execute` deletes for good (see `PermanentRemover`) or asks simctl to erase, checking
/// every reason a target was safe again right before touching it.
public final class ClaudeSpacePurgeService: Sendable {
    public static let shared = ClaudeSpacePurgeService(environment: .live)

    /// A session worktree touched more recently than this counts as active.
    static let recentActivityWindow: TimeInterval = 24 * 3600
    static let derivedDataIdleWindow: TimeInterval = 3600
    /// A fresh simulator holds about 20 MB: below this, erasing it frees nothing worth it.
    static let simulatorMinimumBytes: Int64 = 50_000_000
    static let maximumConcurrentWorktreeScans = 6

    private let environment: ClaudePurgeEnvironment

    public init(environment: ClaudePurgeEnvironment) {
        self.environment = environment
    }

    // MARK: - Plan

    public func makePlan(progress: @escaping @Sendable (String) -> Void = { _ in }) async -> ClaudePurgePlan {
        let now = environment.now()
        let workingDirectories = await environment.workingDirectories.workingDirectories()
        let executables = await environment.workingDirectories.executablePaths()

        progress(String(localized: "Recherche des worktrees Claude et des projets…"))
        let artifacts = await artifactDeletions(workingDirectories: workingDirectories, now: now)
        progress(String(localized: "Recherche des anciennes versions et des builds…"))
        let files = await Blocking.run { [environment] in
            Self.fileDeletions(in: environment, executables: executables, now: now)
        }
        progress(String(localized: "Recherche des caches…"))
        let caches = await Blocking.run { [environment] in
            Self.cacheDeletions(in: environment, executables: executables, now: now)
        }
        progress(String(localized: "Mesure de l'espace occupé…"))
        let deletions = artifacts.deletions + files + caches.deletions
        let sizes = await environment.diskUsage.allocatedBytes(of: deletions.map(\.url))
        progress(String(localized: "Inventaire des simulateurs…"))
        let simulators = await simulatorTargets()

        let deletionTargets = deletions.compactMap { deletion -> ClaudePurgeTarget? in
            let size = sizes[deletion.url] ?? 0
            guard size >= environment.minimumFreeableBytes else { return nil }
            return ClaudePurgeTarget(
                category: deletion.category,
                action: .delete(deletion.url, within: deletion.root),
                label: deletion.label,
                sizeBytes: size,
                ownerApp: deletion.ownerApp
            )
        }
        return ClaudePurgePlan(
            targets: deletionTargets + simulators.targets,
            skipped: artifacts.skips + caches.skips + simulators.skips,
            createdAt: now
        )
    }

    struct PendingDeletion: Sendable {
        let category: ClaudePurgeCategory
        let url: URL
        let root: URL
        let label: String
        var ownerApp: ClaudePurgeOwnerApp?
    }

    /// A work tree whose ignored build output may be offered, and how it is filed.
    struct ArtifactHost: Sendable {
        let url: URL
        let displayName: String
        /// Kept ready by the Claude app for a future session: idle whatever its dates say.
        let isKeptInReserve: Bool
        let idleCategory: ClaudePurgeCategory
        let recentCategory: ClaudePurgeCategory
    }

    /// Claude worktrees first, then project work trees not already listed as worktrees.
    private func artifactHosts() -> [ArtifactHost] {
        let worktrees = environment.worktreeLocator.locate().map { worktree in
            ArtifactHost(url: worktree.url, displayName: worktree.displayName, isKeptInReserve: worktree.lease == .pool,
                         idleCategory: .idleWorktreeArtifacts, recentCategory: .recentWorktreeArtifacts)
        }
        var seen = Set(worktrees.map { FilePaths.canonical($0.url) })
        let projects = ProjectRepositoryLocator(roots: environment.projectRoots).locate().compactMap { project -> ArtifactHost? in
            guard seen.insert(FilePaths.canonical(project.url)).inserted else { return nil }
            return ArtifactHost(url: project.url, displayName: project.displayName, isKeptInReserve: false,
                                idleCategory: .idleProjectArtifacts, recentCategory: .recentProjectArtifacts)
        }
        return worktrees + projects
    }

    private func artifactDeletions(workingDirectories: Set<String>?, now: Date) async -> (deletions: [PendingDeletion], skips: [ClaudePurgeSkip]) {
        let hosts = await Blocking.run { [self] in artifactHosts() }
        guard !hosts.isEmpty else { return ([], []) }
        guard let workingDirectories else {
            return ([], [ClaudePurgeSkip(label: String(localized: "Worktrees et projets"), reason: String(localized: "Processus en cours illisibles : aucun dossier de build n'est touché."))])
        }

        let scans = await scanArtifacts(of: hosts)
        let recentCutoff = now.addingTimeInterval(-Self.recentActivityWindow)
        var deletions: [PendingDeletion] = []
        var skips: [ClaudePurgeSkip] = []
        for (host, artifacts) in scans where !artifacts.isEmpty {
            if WorkingDirectoryUse.isInUse(FilePaths.canonical(host.url), workingDirectories: workingDirectories) {
                skips.append(ClaudePurgeSkip(label: host.displayName, reason: String(localized: "Une session ou un processus y travaille en ce moment.")))
                continue
            }
            let isRecent = Self.isRecentlyActive(host, since: recentCutoff, transcripts: environment.claudeProjectsDirectory)
            let category = isRecent ? host.recentCategory : host.idleCategory
            for artifact in artifacts {
                let label = "\(host.displayName) · \(artifact.relativePath)"
                if BuildArtifactFinder.holdsReleaseArchive(artifact.url) {
                    skips.append(ClaudePurgeSkip(label: label, reason: String(localized: "Contient une archive Xcode ou un .ipa : laissé en place.")))
                    continue
                }
                deletions.append(PendingDeletion(category: category, url: artifact.url, root: host.url, label: label))
            }
        }
        return (deletions, skips)
    }

    /// Runs the artifact finder over every host, a few at a time, in a stable order.
    private func scanArtifacts(of hosts: [ArtifactHost]) async -> [(ArtifactHost, [BuildArtifact])] {
        let finder = environment.artifactFinder
        let found = await withTaskGroup(of: (Int, [BuildArtifact]).self) { group in
            var results: [Int: [BuildArtifact]] = [:]
            var pending = Array(hosts.enumerated())[...]
            for _ in 0..<Self.maximumConcurrentWorktreeScans {
                guard let (index, host) = pending.popFirst() else { break }
                group.addTask { (index, await finder.findArtifacts(in: host.url)) }
            }
            while let (index, artifacts) = await group.next() {
                results[index] = artifacts
                if let (nextIndex, host) = pending.popFirst() {
                    group.addTask { (nextIndex, await finder.findArtifacts(in: host.url)) }
                }
            }
            return results
        }
        return hosts.indices.map { (hosts[$0], found[$0] ?? []) }
    }

    static func isRecentlyActive(_ host: ArtifactHost, since cutoff: Date, transcripts: URL?) -> Bool {
        guard !host.isKeptInReserve else { return false }
        return (lastActivity(of: host.url, transcripts: transcripts) ?? .distantPast) >= cutoff
    }

    /// Latest activity in a work tree: git's index, HEAD and reflog, the root folder, and
    /// the Claude conversations held there (a session can edit for hours without git).
    static func lastActivity(of worktree: URL, transcripts: URL?) -> Date? {
        var candidates = [worktree]
        if let gitDirectory = gitDirectory(of: worktree) {
            candidates += ["index", "HEAD", "logs/HEAD"].map { gitDirectory.appendingPathComponent($0) }
        }
        if let transcripts {
            let spellings = Set([worktree.path, FilePaths.canonical(worktree)])
            for spelling in spellings {
                let folder = transcripts.appendingPathComponent(transcriptFolderName(forWorkingDirectory: spelling))
                candidates.append(folder)
                candidates += (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            }
        }
        return candidates.compactMap(FilePaths.modificationDate(of:)).max()
    }

    /// Claude Code stores a session's transcripts in `~/.claude/projects/<name>`, where
    /// `<name>` is the working directory with every non-alphanumeric UTF-16 unit as `-`.
    static func transcriptFolderName(forWorkingDirectory path: String) -> String {
        let units = path.utf16.map { unit -> UInt16 in
            let isAlphanumeric = (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
            return isAlphanumeric ? unit : 0x2D
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// The administrative folder a worktree's `.git` file points at.
    static func gitDirectory(of worktree: URL) -> URL? {
        let marker = worktree.appendingPathComponent(".git")
        if FilePaths.isDirectory(marker) { return marker }
        guard let content = try? String(contentsOf: marker, encoding: .utf8),
              let line = content.split(separator: "\n").first,
              line.hasPrefix("gitdir: ") else { return nil }
        let path = line.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespaces)
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : worktree.appendingPathComponent(path).standardizedFileURL
    }

    private static func fileDeletions(in environment: ClaudePurgeEnvironment, executables: Set<String>?, now: Date) -> [PendingDeletion] {
        // Without the list of running binaries, no version can be proven unused.
        let versions = executables.map { running in
            environment.claudeVersions.staleVersions().filter { !isExecuted($0, by: running) }
        } ?? []
        var deletions = versions.map { version in
            PendingDeletion(category: .claudeCodeVersions, url: version, root: environment.claudeVersions.versionsDirectory, label: "Claude Code \(version.lastPathComponent)")
        }
        let buildCutoff = now.addingTimeInterval(-derivedDataIdleWindow)
        deletions += StaleEntriesLocator.staleEntries(in: environment.derivedDataDirectory, untouchedSince: buildCutoff)
            .map { PendingDeletion(category: .derivedData, url: $0, root: environment.derivedDataDirectory, label: $0.lastPathComponent) }
        return deletions
    }

    /// True when a running process executes `version` or a file inside it.
    static func isExecuted(_ version: URL, by executables: Set<String>) -> Bool {
        let path = FilePaths.comparable(FilePaths.canonical(version))
        return executables.contains { FilePaths.isSameOrInside(FilePaths.comparable($0), path) }
    }

    private func simulatorTargets() async -> (targets: [ClaudePurgeTarget], skips: [ClaudePurgeSkip]) {
        guard let devices = try? await environment.simulators.devices() else { return ([], []) }
        var targets: [ClaudePurgeTarget] = []
        var skips: [ClaudePurgeSkip] = []
        for device in devices where device.isAvailable && device.dataSizeBytes >= Self.simulatorMinimumBytes {
            let label = String(localized: "Simulateur \(device.name)")
            if device.isBooted {
                skips.append(ClaudePurgeSkip(label: label, reason: String(localized: "Allumé : éteignez-le pour le remettre à zéro.")))
            } else {
                targets.append(ClaudePurgeTarget(category: .simulators, action: .eraseSimulator(udid: device.udid), label: label, sizeBytes: device.dataSizeBytes))
            }
        }
        let unavailable = devices.filter { !$0.isAvailable }
        if !unavailable.isEmpty {
            targets.append(ClaudePurgeTarget(
                category: .simulators,
                action: .deleteUnavailableSimulators,
                label: String(localized: "Simulateurs sans runtime (\(unavailable.count))"),
                sizeBytes: unavailable.reduce(0) { $0 + $1.dataSizeBytes }
            ))
        }
        return (targets, skips)
    }

    // MARK: - Execute

    public func execute(
        _ plan: ClaudePurgePlan,
        categories: Set<ClaudePurgeCategory>,
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async -> ClaudePurgeResult {
        var context = ExecutionContext(
            now: environment.now(),
            workingDirectories: await environment.workingDirectories.workingDirectories(),
            executables: await environment.workingDirectories.executablePaths()
        )
        guard !plan.isExpired(at: context.now) else {
            let failure = ClaudePurgeFailure(label: String(localized: "Analyse"), message: String(localized: "Analyse trop ancienne : relancez-la avant de supprimer."))
            return ClaudePurgeResult(freedBytes: 0, removedCount: 0, failures: [failure], volumeGainBytes: nil)
        }

        let selected = plan.targets.filter { categories.contains($0.category) }
        let capacityBefore = Self.availableCapacity()
        var freedBytes: Int64 = 0
        var removedCount = 0
        var failures: [ClaudePurgeFailure] = []
        for target in selected {
            progress(String(localized: "Suppression : \(target.label)"))
            do {
                try await revalidate(target, context: &context)
                try await perform(target)
                freedBytes += target.sizeBytes
                removedCount += 1
            } catch {
                failures.append(ClaudePurgeFailure(label: target.label, message: error.localizedDescription))
            }
        }

        var gain: Int64?
        if let before = capacityBefore, let after = Self.availableCapacity() {
            gain = after - before
        }
        return ClaudePurgeResult(freedBytes: freedBytes, removedCount: removedCount, failures: failures, volumeGainBytes: gain)
    }

    /// What execution checks again, read once per run.
    struct ExecutionContext {
        let now: Date
        let workingDirectories: Set<String>?
        let executables: Set<String>?
        /// Artifacts still valid per worktree, found again with git at execution time.
        var currentArtifacts: [String: Set<String>] = [:]
    }

    enum StepError: Error, LocalizedError {
        case inUse
        case processesUnreadable
        case changedSincePlan
        case refused(String)

        var errorDescription: String? {
            switch self {
            case .inUse: return String(localized: "Utilisé par un processus : laissé en place.")
            case .processesUnreadable: return String(localized: "Processus en cours illisibles : laissé en place.")
            case .changedSincePlan: return String(localized: "A changé depuis l'analyse : laissé en place.")
            case .refused(let reason): return reason
            }
        }
    }

    /// The plan is a snapshot: before each deletion, the reasons it was safe are checked again.
    private func revalidate(_ target: ClaudePurgeTarget, context: inout ExecutionContext) async throws {
        guard case .delete(let url, let root) = target.action else { return }
        switch target.category {
        case .idleWorktreeArtifacts, .recentWorktreeArtifacts, .idleProjectArtifacts, .recentProjectArtifacts:
            guard let workingDirectories = context.workingDirectories else { throw StepError.processesUnreadable }
            if WorkingDirectoryUse.isInUse(FilePaths.canonical(root), workingDirectories: workingDirectories) { throw StepError.inUse }
            let key = FilePaths.canonical(root)
            if context.currentArtifacts[key] == nil {
                let artifacts = await environment.artifactFinder.findArtifacts(in: root)
                context.currentArtifacts[key] = Set(artifacts.map { FilePaths.canonical($0.url) })
            }
            guard context.currentArtifacts[key]?.contains(FilePaths.canonical(url)) == true else { throw StepError.changedSincePlan }
            if await Blocking.run({ BuildArtifactFinder.holdsReleaseArchive(url) }) { throw StepError.changedSincePlan }
        case .claudeCodeVersions:
            guard let executables = context.executables else { throw StepError.processesUnreadable }
            if Self.isExecuted(url, by: executables) { throw StepError.inUse }
        case .derivedData:
            let cutoff = context.now.addingTimeInterval(-Self.derivedDataIdleWindow)
            if await Blocking.run({ StaleEntriesLocator.hasActivity(in: url, since: cutoff) }) { throw StepError.changedSincePlan }
        case .deviceSupport, .toolCaches, .appCaches, .photoPreviews:
            let executables = context.executables
            let now = context.now
            let refusal = await Blocking.run { [environment] in
                Self.cacheRefusal(url, category: target.category, ownerApp: target.ownerApp,
                                  environment: environment, executables: executables, now: now)
            }
            if let refusal { throw StepError.refused(refusal) }
        case .simulators:
            return
        }
    }

    private func perform(_ target: ClaudePurgeTarget) async throws {
        switch target.action {
        case .delete(let url, let root):
            let remover = PermanentRemover(operationLog: environment.operationLog)
            try await Blocking.runThrowing { try remover.remove(url, within: root) }
        case .eraseSimulator(let udid):
            try await environment.simulators.erase(udid: udid)
        case .deleteUnavailableSimulators:
            try await environment.simulators.deleteUnavailable()
        }
    }

    private static func availableCapacity() -> Int64? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
