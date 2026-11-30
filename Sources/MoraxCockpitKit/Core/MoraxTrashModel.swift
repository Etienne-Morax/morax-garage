import Foundation
import Observation

/// State of « Vider ce que Morax a mis à la Corbeille » for the « Libérer l'espace » sheet.
///
/// Planning re-checks every ledger entry (identity, open files), so it runs off the main
/// actor. Emptying needs the user's confirmation of the exact count and size shown.
@Observable
@MainActor
public final class MoraxTrashModel {
    public static let shared = MoraxTrashModel()

    public enum Phase: Equatable, Sendable {
        case idle
        case planning
        case ready
        case emptying
        case finished
    }

    public private(set) var phase: Phase = .idle
    public private(set) var plan: TrashEmptyPlan?
    public private(set) var summary: TrashEmptySummary?
    public private(set) var errorMessage: String?

    private let emptier: MoraxTrashEmptier

    public init(emptier: MoraxTrashEmptier = MoraxTrashEmptier()) {
        self.emptier = emptier
    }

    public var canEmpty: Bool {
        phase == .ready && (plan?.readyCount ?? 0) > 0
    }

    /// Text of the confirmation step, `nil` when there is nothing to empty.
    public var confirmationPrompt: String? {
        guard let plan, plan.readyCount > 0 else { return nil }
        return TrashEmptySummary.confirmationPrompt(for: plan)
    }

    /// Entries left out of the plan, worded for the sheet.
    public var skippedLines: [String] {
        guard let plan else { return [] }
        var counts: [TrashEmptySkipReason: Int] = [:]
        for skipped in plan.skipped { counts[skipped.reason, default: 0] += 1 }
        var lines: [String] = []
        if let inUse = counts[.inUse] {
            lines.append(String(localized: "\(inUse) élément(s) encore utilisé(s) par un processus : laissé(s) en place."))
        }
        if let missing = counts[.missing] {
            lines.append(String(localized: "\(missing) élément(s) ne sont plus dans la Corbeille."))
        }
        if let changed = counts[.changed] {
            lines.append(String(localized: "\(changed) élément(s) ne sont plus ce que Morax y avait mis : laissé(s)."))
        }
        if let outside = counts[.outsideTrash] {
            lines.append(String(localized: "\(outside) élément(s) hors de la Corbeille : ignoré(s)."))
        }
        return lines
    }

    public func refresh() {
        guard phase != .planning && phase != .emptying else { return }
        phase = .planning
        summary = nil
        errorMessage = nil
        let emptier = self.emptier
        Task {
            let plan = await Task.detached(priority: .userInitiated) { emptier.plan() }.value
            self.plan = plan
            self.phase = .ready
        }
    }

    /// Deletes the plan shown, once the user confirmed it. Nothing happens otherwise.
    public func emptyConfirmed() {
        guard canEmpty, let plan else { return }
        phase = .emptying
        let emptier = self.emptier
        let confirmation = TrashEmptyConfirmation(count: plan.readyCount, bytes: plan.readyBytes)
        Task {
            let outcome: Result<TrashEmptyResult, TrashEmptyFailure> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try emptier.empty(plan, confirmation: confirmation))
                } catch {
                    return .failure(TrashEmptyFailure(message: error.localizedDescription))
                }
            }.value
            switch outcome {
            case .success(let result):
                self.summary = TrashEmptySummary(result: result)
            case .failure(let failure):
                self.errorMessage = failure.message
            }
            self.plan = nil
            self.phase = .finished
        }
    }
}

/// Error text carried back from the background emptying.
public struct TrashEmptyFailure: Error, Sendable {
    public let message: String
}
