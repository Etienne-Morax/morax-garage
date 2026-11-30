import Foundation
import Observation

/// State of the « Libérer l'espace » purge, shared by the dashboard sheet and the menu bar.
///
/// `analyse()` builds a plan and preselects its default categories; nothing is deleted
/// until `purge()`. Work keeps running when the view that started it goes away, and a
/// second analysis or purge is refused while one runs.
@MainActor
@Observable
public final class ClaudeSpacePurgeModel {
    public enum Phase: Equatable, Sendable {
        case idle
        case analysing
        case ready
        case purging
        case finished
    }

    public static let shared = ClaudeSpacePurgeModel()

    public private(set) var phase: Phase = .idle
    public private(set) var statusText = ""
    public private(set) var plan: ClaudePurgePlan?
    public private(set) var result: ClaudePurgeResult?
    public var selection: Set<ClaudePurgeCategory> = []

    @ObservationIgnored private let service: ClaudeSpacePurgeService
    @ObservationIgnored private let afterPurge: @MainActor () async -> Void

    public init(
        service: ClaudeSpacePurgeService = .shared,
        afterPurge: @escaping @MainActor () async -> Void = ClaudeSpacePurgeModel.refreshDiskReadouts
    ) {
        self.service = service
        self.afterPurge = afterPurge
    }

    public var isBusy: Bool {
        phase == .analysing || phase == .purging
    }

    public var selectedBytes: Int64 {
        plan?.bytes(in: selection) ?? 0
    }

    public var canPurge: Bool {
        phase == .ready && !selection.isEmpty
    }

    public func analyse() {
        guard !isBusy else { return }
        phase = .analysing
        statusText = String(localized: "Recherche de ce qui peut se régénérer…")
        plan = nil
        result = nil
        Task {
            let plan = await service.makePlan { text in
                Task { @MainActor in self.report(text, during: .analysing) }
            }
            self.plan = plan
            self.selection = plan.defaultSelection
            self.phase = .ready
        }
    }

    public func toggle(_ category: ClaudePurgeCategory) {
        guard phase == .ready else { return }
        if selection.contains(category) {
            selection.remove(category)
        } else {
            selection.insert(category)
        }
    }

    public func purge() {
        guard canPurge, let plan else { return }
        // A plan left open too long no longer describes the disk: measure again first.
        guard !plan.isExpired(at: Date()) else {
            analyse()
            return
        }
        let categories = selection
        phase = .purging
        statusText = String(localized: "Suppression en cours…")
        Task {
            let result = await service.execute(plan, categories: categories) { text in
                Task { @MainActor in self.report(text, during: .purging) }
            }
            self.result = result
            self.phase = .finished
            await afterPurge()
        }
    }

    /// Back to the start; ignored while an analysis or a purge runs.
    public func reset() {
        guard !isBusy else { return }
        phase = .idle
        statusText = ""
        plan = nil
        result = nil
        selection = []
    }

    public static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Re-reads free space so the dashboard gauges show the gain at once.
    public static func refreshDiskReadouts() async {
        _ = SystemMetricsService.shared.getDiskVolumes(force: true)
        await CacheTelemetryService.shared.refreshCacheTelemetry(force: true)
    }

    private func report(_ text: String, during expected: Phase) {
        guard phase == expected else { return }
        statusText = text
    }
}
