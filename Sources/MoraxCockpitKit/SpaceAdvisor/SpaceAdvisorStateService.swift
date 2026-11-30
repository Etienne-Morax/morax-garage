import Foundation
import Observation

@Observable
@MainActor
public final class SpaceAdvisorStateService {
    public static let shared = SpaceAdvisorStateService()

    public private(set) var suggestions: [SpaceSuggestion] = []
    public private(set) var domainStatuses: [StorageScanDomain: UnifiedScanDomainStatus] = [:]
    public private(set) var isScanning: Bool = false
    public private(set) var isRefreshingSuggestions: Bool = false
    public private(set) var activeScanMode: UnifiedScanMode? = nil
    public private(set) var lastUnifiedScanDate: Date? = nil

    public var selectedSourceFilter: SpaceSuggestionSource? = nil
    public var selectedRiskFilter: RiskTier? = nil
    public var searchQuery: String = ""

    public var isConfirmingTrash: Bool = false
    public private(set) var isTrashing: Bool = false
    public private(set) var trashingProgress: (done: Int, total: Int) = (0, 0)
    public private(set) var lastTrashResult: TrashBatchResult? = nil
    public private(set) var lastTrashErrorMessage: String? = nil
    /// Native cleanup running now (pnpm, uv, npm, Docker/Colima), if any.
    public private(set) var runningNativeCleanup: NativeCleanupKind? = nil
    public private(set) var lastNativeCleanupResult: NativeCleanupResult? = nil

    private let cleanupState: CleanupStateService
    private let storageMapState: StorageMapStateService
    private let aiModelsState: AIModelsStateService
    private let appsState: AppsStateService
    private let cacheTelemetry: CacheTelemetryService
    private let trashService: TrashService
    private let extrasCacheStore: CachedScanStore<SpaceSuggestion>
    private let duplicatesCacheStore: CachedScanStore<SpaceSuggestion>
    private let engine: SpaceSuggestionEngine
    private let maintenanceRecorder: @MainActor (_ startedAt: Date, _ completedAt: Date) -> Void
    private let aiDevScanner: AIDevSpaceScanner
    private let trashRevalidator: AIDevTrashRevalidator
    private let sessionActivity: @Sendable () -> ClaudeSessionActivity
    private let nativeCleanupExecutor: NativeCleanupExecutor
    private var nativeCleanupTask: Task<Void, Never>? = nil

    private var extrasItems: [SpaceSuggestion] = []
    private var duplicateItems: [SpaceSuggestion] = []
    private var lastExtrasScanDate: Date? = nil
    private var trashedURLs: Set<URL> = []
    private var unifiedScanTask: Task<Void, Never>? = nil
    private var trashTask: Task<Void, Never>? = nil
    private var refreshTask: Task<Void, Never>? = nil
    private var lastBuiltFingerprint: InputsFingerprint? = nil
    private var inFlightFingerprint: InputsFingerprint? = nil
    private var storageMapWasStartedByUnifiedScan = false

    private struct InputsFingerprint: Equatable {
        let cleanupSnapshotCount: Int
        let cleanupItemCount: Int
        let cleanupLatestDate: Date?
        let storageRootID: ObjectIdentifier?
        let storageLastScanDate: Date?
        let aiModelsDate: Date?
        let aiModelsCount: Int
        let appsDate: Date?
        let appsCount: Int
        let extrasDate: Date?
        let extrasCount: Int
        let duplicatesCount: Int
        let trashedCount: Int
    }

    public init(
        cleanupState: CleanupStateService = .shared,
        storageMapState: StorageMapStateService = .shared,
        aiModelsState: AIModelsStateService = .shared,
        appsState: AppsStateService = .shared,
        cacheTelemetry: CacheTelemetryService = .shared,
        trashService: TrashService = .shared,
        customCacheDirectory: URL? = nil,
        engine: SpaceSuggestionEngine = SpaceSuggestionEngine(),
        maintenanceRecorder: (@MainActor (_ startedAt: Date, _ completedAt: Date) -> Void)? = nil,
        aiDevScanner: AIDevSpaceScanner = AIDevSpaceScanner(),
        trashRevalidator: AIDevTrashRevalidator = AIDevTrashRevalidator(),
        sessionActivity: (@Sendable () -> ClaudeSessionActivity)? = nil,
        nativeCleanupExecutor: NativeCleanupExecutor = NativeCleanupExecutor()
    ) {
        self.aiDevScanner = aiDevScanner
        self.trashRevalidator = trashRevalidator
        self.sessionActivity = sessionActivity ?? { ClaudeSessionActivity.current() }
        self.nativeCleanupExecutor = nativeCleanupExecutor
        self.cleanupState = cleanupState
        self.storageMapState = storageMapState
        self.aiModelsState = aiModelsState
        self.appsState = appsState
        self.cacheTelemetry = cacheTelemetry
        self.trashService = trashService
        self.extrasCacheStore = CachedScanStore<SpaceSuggestion>(
            fileName: "space_advisor_extras_cache.plist",
            directory: customCacheDirectory
        )
        self.duplicatesCacheStore = CachedScanStore<SpaceSuggestion>(
            fileName: "space_advisor_duplicates_cache.plist",
            directory: customCacheDirectory
        )
        self.engine = engine
        self.maintenanceRecorder = maintenanceRecorder ?? { startedAt, completedAt in
            MoraxOneService.shared.recordMaintenance(startedAt: startedAt, completedAt: completedAt)
        }

        if let snapshot = extrasCacheStore.load() {
            self.extrasItems = SystemExtrasScanner.reclassifyCachedSuggestions(snapshot.items)
            self.lastExtrasScanDate = snapshot.scanDate
        }
        if let dupSnapshot = duplicatesCacheStore.load() {
            self.duplicateItems = DuplicateFileScanner.reclassifyCachedSuggestions(dupSnapshot.items)
        }
        refreshFromSharedState()
    }

    // MARK: - Derived Properties

    public var filteredSuggestions: [SpaceSuggestion] {
        suggestions.filter { suggestion in
            if let sourceFilter = selectedSourceFilter, suggestion.source != sourceFilter {
                return false
            }
            if let riskFilter = selectedRiskFilter, suggestion.riskTier != riskFilter {
                return false
            }
            if !searchQuery.isEmpty {
                let matchesTitle = suggestion.title.localizedStandardContains(searchQuery)
                let matchesSubtitle = suggestion.subtitle.localizedStandardContains(searchQuery)
                if !matchesTitle && !matchesSubtitle {
                    return false
                }
            }
            return true
        }
    }

    public var summary: SpaceSavingsSummary {
        SpaceSuggestionEngine.summarize(suggestions)
    }

    public var selectedSuggestions: [SpaceSuggestion] {
        suggestions.filter(\.isSelected)
    }

    public var selectedCount: Int {
        selectedSuggestions.count
    }

    public var selectedTrashableBytes: Int64 {
        selectedSuggestions.reduce(0) { $0 + $1.sizeBytes }
    }

    public var hasSelectedDestructiveItems: Bool {
        selectedSuggestions.contains { $0.riskTier == .destructive }
    }

    public var selectionRiskSummary: (safe: Int64, rebuild: Int64, destructive: Int64) {
        var safe: Int64 = 0
        var rebuild: Int64 = 0
        var destructive: Int64 = 0
        for item in selectedSuggestions {
            switch item.riskTier {
            case .safe: safe += item.sizeBytes
            case .rebuildCost: rebuild += item.sizeBytes
            case .destructive: destructive += item.sizeBytes
            case .blocked: break
            }
        }
        return (safe, rebuild, destructive)
    }

    public var formattedLastUnifiedScanDate: String? {
        guard let date = lastUnifiedScanDate else { return nil }
        return CleanupStateService.formatDate(date)
    }

    // MARK: - Shared State Sync

    private func currentFingerprint() -> InputsFingerprint {
        let cleanupSnapshots = cleanupState.cachedSnapshots
        let cleanupItemCount = cleanupSnapshots.values.reduce(0) { $0 + $1.items.count }
        let cleanupLatestDate = cleanupSnapshots.values.map(\.scanDate).max()
        return InputsFingerprint(
            cleanupSnapshotCount: cleanupSnapshots.count,
            cleanupItemCount: cleanupItemCount,
            cleanupLatestDate: cleanupLatestDate,
            storageRootID: storageMapState.rootNode.map(ObjectIdentifier.init),
            storageLastScanDate: storageMapState.lastScanDate,
            aiModelsDate: aiModelsState.lastScanDate,
            aiModelsCount: aiModelsState.models.count,
            appsDate: appsState.lastScanDate,
            appsCount: appsState.apps.count,
            extrasDate: lastExtrasScanDate,
            extrasCount: extrasItems.count,
            duplicatesCount: duplicateItems.count,
            trashedCount: trashedURLs.count
        )
    }

    public func refreshFromSharedState() {
        syncDomainStatusesFromSharedServices()

        let dates = [
            cleanupState.cachedSummary(for: .all)?.scanDate,
            storageMapState.lastScanDate,
            aiModelsState.lastScanDate,
            appsState.lastScanDate,
            lastExtrasScanDate
        ].compactMap { $0 }
        if let latest = dates.max() {
            lastUnifiedScanDate = latest
        }

        let fingerprint = currentFingerprint()
        if fingerprint == lastBuiltFingerprint && refreshTask == nil {
            return
        }
        if fingerprint == inFlightFingerprint && refreshTask != nil {
            return
        }

        refreshTask?.cancel()
        inFlightFingerprint = fingerprint
        isRefreshingSuggestions = true

        let engine = self.engine
        let cleanupSnapshots = cleanupState.cachedSnapshots
        let storageRoot = storageMapState.rootNode
        let aiModels = aiModelsState.models
        let apps = appsState.apps
        let extras = extrasItems
        let duplicates = duplicateItems
        let trashed = trashedURLs

        refreshTask = Task.detached(priority: .userInitiated) { [weak self] in
            var built = engine.buildSuggestions(
                cleanupSnapshots: cleanupSnapshots,
                storageRoot: storageRoot,
                aiModels: aiModels,
                apps: apps,
                extras: extras,
                duplicates: duplicates
            )

            if !trashed.isEmpty {
                built.removeAll { suggestion in
                    suggestion.actionKind == .trashURLs
                        && !suggestion.urls.isEmpty
                        && suggestion.urls.allSatisfy { trashed.contains($0.standardizedFileURL) }
                }
            }

            guard !Task.isCancelled else { return }
            let finalBuilt = built

            await MainActor.run { [weak self] in
                guard let self else { return }
                guard self.inFlightFingerprint == fingerprint else { return }

                let previouslySelected = Set(self.suggestions.filter(\.isSelected).map(\.id))
                var updated = finalBuilt
                for i in updated.indices where previouslySelected.contains(updated[i].id) {
                    updated[i].isSelected = true
                }
                self.suggestions = updated
                self.lastBuiltFingerprint = fingerprint
                self.inFlightFingerprint = nil
                self.refreshTask = nil
                self.isRefreshingSuggestions = false
            }
        }
    }

    private func syncDomainStatusesFromSharedServices() {
        if !(domainStatuses[.cleanup]?.isScanning ?? false) {
            if let summary = cleanupState.cachedSummary(for: .all) {
                let formatted = ByteCountFormatter.string(fromByteCount: summary.bytes, countStyle: .file)
                domainStatuses[.cleanup] = .completed(
                    date: summary.scanDate,
                    summary: "\(formatted) (\(summary.itemCount))"
                )
            } else if cleanupState.isScanning {
                domainStatuses[.cleanup] = .scanning(progress: String(localized: "Scan en cours…"))
            } else {
                domainStatuses[.cleanup] = .idle
            }
        }

        if !(domainStatuses[.storageMap]?.isScanning ?? false) {
            if storageMapState.isScanning {
                domainStatuses[.storageMap] = .scanning(progress: String(localized: "Analyse du disque…"))
            } else if let date = storageMapState.lastScanDate, let root = storageMapState.rootNode {
                domainStatuses[.storageMap] = .completed(
                    date: date,
                    summary: root.formattedAllocatedSize
                )
            } else {
                domainStatuses[.storageMap] = .idle
            }
        }

        if !(domainStatuses[.aiModels]?.isScanning ?? false) {
            if aiModelsState.isScanning {
                domainStatuses[.aiModels] = .scanning(progress: String(localized: "Scan modèles…"))
            } else if let date = aiModelsState.lastScanDate {
                let formatted = ByteCountFormatter.string(fromByteCount: aiModelsState.totalBytes, countStyle: .file)
                domainStatuses[.aiModels] = .completed(
                    date: date,
                    summary: String(localized: "\(aiModelsState.models.count) modèle(s) • \(formatted)")
                )
            } else {
                domainStatuses[.aiModels] = .idle
            }
        }

        if !(domainStatuses[.apps]?.isScanning ?? false) {
            if appsState.isScanning {
                domainStatuses[.apps] = .scanning(progress: String(localized: "Inventaire apps…"))
            } else if let date = appsState.lastScanDate {
                domainStatuses[.apps] = .completed(
                    date: date,
                    summary: String(localized: "\(appsState.apps.count) apps")
                )
            } else {
                domainStatuses[.apps] = .idle
            }
        }

        if !(domainStatuses[.extras]?.isScanning ?? false) {
            if let date = lastExtrasScanDate {
                // Same rules as the totals: blocked rows and upper-bound sizes do not count.
                let total = SpaceSuggestionEngine.summarize(extrasItems).totalBytes
                let formatted = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                domainStatuses[.extras] = .completed(
                    date: date,
                    summary: String(localized: "\(extrasItems.count) cible(s) • \(formatted)")
                )
            } else {
                domainStatuses[.extras] = .idle
            }
        }
    }

    // MARK: - Unified & Domain Scans

    public func runUnifiedScan(mode: UnifiedScanMode) {
        unifiedScanTask?.cancel()
        if storageMapWasStartedByUnifiedScan && storageMapState.isScanning {
            storageMapState.cancelScan()
        }
        storageMapWasStartedByUnifiedScan = false

        isScanning = true
        activeScanMode = mode
        lastTrashResult = nil
        lastTrashErrorMessage = nil

        unifiedScanTask = Task { @MainActor [weak self] in
            guard let self else { return }

            await self.runCleanupDomain()
            if Task.isCancelled { return self.finishUnifiedScan(cancelled: true) }

            await self.runAIModelsDomain()
            if Task.isCancelled { return self.finishUnifiedScan(cancelled: true) }

            await self.runAppsDomain()
            if Task.isCancelled { return self.finishUnifiedScan(cancelled: true) }

            await self.runExtrasDomain()
            if Task.isCancelled { return self.finishUnifiedScan(cancelled: true) }

            if mode == .full {
                self.storageMapWasStartedByUnifiedScan = true
                await self.runStorageMapDomain()
                self.storageMapWasStartedByUnifiedScan = false
                if Task.isCancelled { return self.finishUnifiedScan(cancelled: true) }
            }

            self.finishUnifiedScan(cancelled: false)
        }
    }

    public func scanDomain(_ domain: StorageScanDomain) {
        guard !isScanning else { return }
        isScanning = true
        activeScanMode = nil

        unifiedScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            switch domain {
            case .cleanup:
                await self.runCleanupDomain()
            case .storageMap:
                self.storageMapWasStartedByUnifiedScan = true
                await self.runStorageMapDomain()
                self.storageMapWasStartedByUnifiedScan = false
            case .aiModels:
                await self.runAIModelsDomain()
            case .apps:
                await self.runAppsDomain()
            case .extras:
                if self.appsState.apps.isEmpty {
                    await self.runAppsDomain()
                }
                if !Task.isCancelled {
                    await self.runExtrasDomain()
                }
            }
            self.finishUnifiedScan(cancelled: Task.isCancelled)
        }
    }

    public func cancelScan() {
        unifiedScanTask?.cancel()
        unifiedScanTask = nil
        if storageMapWasStartedByUnifiedScan && storageMapState.isScanning {
            storageMapState.cancelScan()
        }
        storageMapWasStartedByUnifiedScan = false
        isScanning = false
        activeScanMode = nil
        syncDomainStatusesFromSharedServices()
    }

    private func finishUnifiedScan(cancelled: Bool) {
        if !cancelled {
            lastUnifiedScanDate = Date()
        }
        isScanning = false
        activeScanMode = nil
        refreshFromSharedState()
    }

    private func runCleanupDomain() async {
        domainStatuses[.cleanup] = .scanning(progress: String(localized: "Préparation…"))
        let snapshots = await cleanupState.scanAllConcreteScanners { [weak self] progress in
            Task { @MainActor in
                guard let self, self.isScanning else { return }
                self.domainStatuses[.cleanup] = .scanning(progress: progress)
            }
        }
        guard !Task.isCancelled else { return }
        await cacheTelemetry.ingestFromCleanupSnapshots(snapshots)
        domainStatuses[.cleanup] = .idle
        refreshFromSharedState()
    }

    private func runAIModelsDomain() async {
        domainStatuses[.aiModels] = .scanning(progress: String(localized: "Recherche des modèles…"))
        await aiModelsState.scan(force: true)
        guard !Task.isCancelled else { return }
        domainStatuses[.aiModels] = .idle
        refreshFromSharedState()
    }

    private func runAppsDomain() async {
        domainStatuses[.apps] = .scanning(progress: String(localized: "Inventaire des apps…"))
        await appsState.loadApps(force: true)
        guard !Task.isCancelled else { return }
        domainStatuses[.apps] = .idle
        refreshFromSharedState()
    }

    private func runExtrasDomain() async {
        domainStatuses[.extras] = .scanning(progress: String(localized: "Xcode, iOS, agents IA, Docker, doublons…"))
        let installedApps = appsState.apps
        let existingRoot = storageMapState.rootNode
        let aiDevScanner = self.aiDevScanner
        let (scannedExtras, scannedDuplicates) = await Task.detached(priority: .userInitiated) {
            let extras = SystemExtrasScanner().scan(installedApps: installedApps) + aiDevScanner.scan()
            let dupScanner = DuplicateFileScanner()
            let duplicates: [SpaceSuggestion]
            if let existingRoot {
                duplicates = dupScanner.scan(storageRoot: existingRoot)
            } else {
                let home = FileManager.default.homeDirectoryForCurrentUser
                duplicates = dupScanner.scan(directories: [
                    home.appendingPathComponent("Downloads"),
                    home.appendingPathComponent("Desktop")
                ])
            }
            return (extras, duplicates)
        }.value
        guard !Task.isCancelled else { return }

        let now = Date()
        extrasItems = scannedExtras
        duplicateItems = scannedDuplicates
        lastExtrasScanDate = now
        extrasCacheStore.save(items: scannedExtras, scanDate: now)
        duplicatesCacheStore.save(items: scannedDuplicates, scanDate: now)
        domainStatuses[.extras] = .idle
        refreshFromSharedState()
    }

    private func runStorageMapDomain() async {
        domainStatuses[.storageMap] = .scanning(progress: String(localized: "Analyse du disque…"))
        await storageMapState.scanAndWait()
        guard !Task.isCancelled else { return }
        if let err = storageMapState.lastErrorMessage {
            domainStatuses[.storageMap] = .failed(err)
        } else {
            trashedURLs.removeAll()
            if let rootNode = storageMapState.rootNode {
                domainStatuses[.storageMap] = .scanning(progress: String(localized: "Recherche de doublons SHA-256…"))
                let scannedDuplicates = await Task.detached(priority: .userInitiated) {
                    DuplicateFileScanner().scan(storageRoot: rootNode)
                }.value
                if !Task.isCancelled {
                    duplicateItems = scannedDuplicates
                    duplicatesCacheStore.save(items: scannedDuplicates, scanDate: Date())
                }
            }
            domainStatuses[.storageMap] = .idle
        }
        refreshFromSharedState()
    }

    // MARK: - Selection Helpers

    public func toggleSelection(id: String) {
        guard let index = suggestions.firstIndex(where: { $0.id == id }) else { return }
        suggestions[index].isSelected.toggle()
    }

    public func selectAllSafe() {
        suggestions = SpaceSuggestionEngine.selecting(suggestions, tiers: [.safe])
    }

    /// Safe items plus those that cost a rebuild (caches, build artefacts, plugin caches).
    /// Sensitive items stay one-by-one.
    public func selectAllSafeAndRebuildable() {
        suggestions = SpaceSuggestionEngine.selecting(suggestions, tiers: [.safe, .rebuildCost])
    }

    public func deselectAll() {
        for index in suggestions.indices {
            suggestions[index].isSelected = false
        }
    }

    // MARK: - Native Cleanups

    /// Runs a row's own cleanup command (never the Trash). The executor re-checks that
    /// the tool is installed and idle first, and measures the free space gained.
    public func runNativeCleanup(_ kind: NativeCleanupKind) {
        guard runningNativeCleanup == nil else { return }
        runningNativeCleanup = kind
        lastNativeCleanupResult = nil
        let executor = nativeCleanupExecutor
        let startedAt = Date()
        nativeCleanupTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = executor.run(kind)
            await self?.applyNativeCleanupResult(result, startedAt: startedAt)
        }
    }

    public func dismissNativeCleanupResult() {
        lastNativeCleanupResult = nil
    }

    private func applyNativeCleanupResult(_ result: NativeCleanupResult, startedAt: Date) {
        runningNativeCleanup = nil
        lastNativeCleanupResult = result
        nativeCleanupTask = nil
        guard result.outcome == .completed else { return }
        let now = Date()
        extrasItems.removeAll { $0.actionKind == .nativeCleanup(result.kind) }
        extrasCacheStore.save(items: extrasItems, scanDate: lastExtrasScanDate ?? now)
        maintenanceRecorder(startedAt, now)
        refreshFromSharedState()
    }

    // MARK: - Trashing

    public func dismissTrashFeedback() {
        lastTrashResult = nil
        lastTrashErrorMessage = nil
    }

    public func executeSelectedTrash(confirmDestructive: Bool = false, allowLargeBatch: Bool = false) {
        let targets = selectedSuggestions.filter(\.canTrashDirectly)
        guard !targets.isEmpty else {
            isConfirmingTrash = false
            return
        }

        let containsDestructive = targets.contains { $0.riskTier == .destructive }
        if containsDestructive && !confirmDestructive {
            return
        }

        var uniqueURLs: [URL] = []
        var seen = Set<URL>()
        for suggestion in targets {
            for url in suggestion.urls {
                let std = url.standardizedFileURL
                if seen.insert(std).inserted {
                    uniqueURLs.append(std)
                }
            }
        }

        guard !uniqueURLs.isEmpty else {
            isConfirmingTrash = false
            return
        }

        isConfirmingTrash = false
        isTrashing = true
        trashingProgress = (0, uniqueURLs.count)
        lastTrashErrorMessage = nil
        lastTrashResult = nil

        let startedAt = Date()
        let service = self.trashService
        let revalidator = self.trashRevalidator
        let activity = self.sessionActivity
        trashTask?.cancel()
        trashTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                // Scratchpads and Codex rows come from a cached scan: a session may have
                // started since. Re-check them now, by path.
                let (kept, held) = revalidator.partition(uniqueURLs, activity: activity())
                let requests = kept.map {
                    TrashRequest(url: $0, scanRoot: SafetyGate.containmentRoot(for: $0))
                }
                let batch = try await service.trashBatch(
                    requests: requests,
                    allowLargeBatch: allowLargeBatch
                ) { [weak self] done, total in
                    Task { @MainActor [weak self] in
                        guard let self, self.isTrashing else { return }
                        self.trashingProgress = (done, total)
                    }
                }
                let result = batch.addingInUse(held.count)
                guard !Task.isCancelled else { return }
                await self?.applyTrashResult(result, startedAt: startedAt)
            } catch {
                guard !Task.isCancelled else { return }
                await self?.failTrash(error)
            }
        }
    }

    private func applyTrashResult(_ result: TrashBatchResult, startedAt: Date) {
        let trashedSet = Set(result.items.filter(\.isSuccess).map { $0.sourceURL.standardizedFileURL })
        let now = Date()

        cleanupState.removeTrashedURLs(trashedSet)

        if !trashedSet.isEmpty {
            trashedURLs.formUnion(trashedSet)
            extrasItems = Self.pruneTrashedURLs(from: extrasItems, trashedSet: trashedSet)
            duplicateItems = Self.pruneTrashedURLs(from: duplicateItems, trashedSet: trashedSet)
            extrasCacheStore.save(items: extrasItems, scanDate: now)
            duplicatesCacheStore.save(items: duplicateItems, scanDate: now)
            maintenanceRecorder(startedAt, now)
        }

        lastTrashResult = result
        isTrashing = false
        deselectAll()
        refreshFromSharedState()
    }

    private static func pruneTrashedURLs(
        from items: [SpaceSuggestion],
        trashedSet: Set<URL>
    ) -> [SpaceSuggestion] {
        items.compactMap { item in
            let remaining = item.urls.filter { !trashedSet.contains($0.standardizedFileURL) }
            if remaining.isEmpty && item.actionKind == .trashURLs {
                return nil
            }
            return SpaceSuggestion(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                source: item.source,
                sizeBytes: item.sizeBytes,
                itemCount: remaining.count,
                riskTier: item.riskTier,
                riskReason: item.riskReason,
                impactScore: item.impactScore,
                urls: remaining,
                actionKind: item.actionKind,
                targetTabID: item.targetTabID,
                lastModifiedDate: item.lastModifiedDate,
                isSelected: false
            )
        }
    }

    private func failTrash(_ error: Error) {
        lastTrashErrorMessage = String(localized: "Aucun élément déplacé vers la Corbeille : \(error.localizedDescription)")
        isTrashing = false
    }
}
