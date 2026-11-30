import Foundation

/// Why a ledger entry is not deleted.
public enum TrashEmptySkipReason: String, Sendable, Equatable {
    /// No longer in the Trash (put back, or emptied by someone else).
    case missing
    /// Something else now sits at that path, or it is no longer where Morax put it.
    case changed
    /// A running process works in it or holds a file open inside it.
    case inUse
    /// Its path is not inside a Trash folder: never deleted from here.
    case outsideTrash
}

public enum TrashEmptyCheck: Sendable, Equatable {
    case ready
    case skip(TrashEmptySkipReason)
}

/// What emptying would delete, shown to the user before anything happens.
public struct TrashEmptyPlan: Sendable, Equatable {
    public let ready: [TrashLedgerEntry]
    public let skipped: [(entry: TrashLedgerEntry, reason: TrashEmptySkipReason)]

    public var readyCount: Int { ready.count }
    public var readyBytes: Int64 { ready.reduce(0) { $0 + $1.sizeBytes } }

    public static func == (lhs: TrashEmptyPlan, rhs: TrashEmptyPlan) -> Bool {
        lhs.ready == rhs.ready
            && lhs.skipped.map(\.entry) == rhs.skipped.map(\.entry)
            && lhs.skipped.map(\.reason) == rhs.skipped.map(\.reason)
    }
}

/// The user's explicit go for one plan: the count and size they were shown.
public struct TrashEmptyConfirmation: Sendable, Equatable {
    public let count: Int
    public let bytes: Int64

    public init(count: Int, bytes: Int64) {
        self.count = count
        self.bytes = bytes
    }
}

public enum TrashEmptyError: Error, Equatable, LocalizedError {
    /// The confirmation does not match the plan: nothing deleted.
    case confirmationMismatch

    public var errorDescription: String? {
        String(localized: "La confirmation ne correspond pas à la liste affichée : rien n'a été supprimé.")
    }
}

public struct TrashEmptyResult: Sendable, Equatable {
    public let deletedCount: Int
    public let deletedBytes: Int64
    public let skippedMissing: Int
    public let skippedChanged: Int
    public let skippedInUse: Int
    public let skippedOutsideTrash: Int
    public let failedCount: Int
    /// Free space gained on the volume, measured before and after; `nil` when unreadable.
    public let measuredFreedBytes: Int64?

    public var skippedCount: Int { skippedMissing + skippedChanged + skippedInUse + skippedOutsideTrash }
}

/// Permanently deletes what Morax put in the Trash, and nothing else.
///
/// It works only from the ledger: it never lists the Trash, never asks Finder to empty
/// it, and re-checks each entry's identity and use right before deleting it.
public struct MoraxTrashEmptier: Sendable {
    public typealias Remover = @Sendable (URL) throws -> Void
    public typealias UsageReader = @Sendable () -> ProcessPathUsage?
    public typealias FreeSpaceReader = @Sendable () -> Int64?

    private let ledger: MoraxTrashLedger
    /// The user's Trash; items on other volumes live under `.Trashes/<uid>`.
    private let trashDirectory: URL
    private let remover: Remover
    private let usage: UsageReader
    private let freeSpace: FreeSpaceReader

    public init(
        ledger: MoraxTrashLedger = .shared,
        trashDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"),
        remover: @escaping Remover = { try FileManager.default.removeItem(at: $0) },
        usage: @escaping UsageReader = { ProcessPathUsage.current() },
        freeSpace: FreeSpaceReader? = nil
    ) {
        self.ledger = ledger
        self.trashDirectory = trashDirectory
        self.remover = remover
        self.usage = usage
        self.freeSpace = freeSpace ?? {
            let values = try? trashDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            return values?.volumeAvailableCapacity.map(Int64.init)
        }
    }

    public func plan() -> TrashEmptyPlan {
        let processes = usage()
        var ready: [TrashLedgerEntry] = []
        var skipped: [(TrashLedgerEntry, TrashEmptySkipReason)] = []
        for entry in ledger.entries() {
            switch check(entry, processes: processes) {
            case .ready: ready.append(entry)
            case .skip(let reason): skipped.append((entry, reason))
            }
        }
        return TrashEmptyPlan(ready: ready, skipped: skipped.map { (entry: $0.0, reason: $0.1) })
    }

    /// Deletes the plan's ready entries, each re-checked just before. Throws, deleting
    /// nothing, unless `confirmation` repeats the count and size the plan showed.
    public func empty(_ plan: TrashEmptyPlan, confirmation: TrashEmptyConfirmation) throws -> TrashEmptyResult {
        guard confirmation.count == plan.readyCount, confirmation.bytes == plan.readyBytes, plan.readyCount > 0 else {
            throw TrashEmptyError.confirmationMismatch
        }
        let before = freeSpace()
        let processes = usage()
        var deleted = 0
        var deletedBytes: Int64 = 0
        var failed = 0
        var skips: [TrashEmptySkipReason: Int] = [:]
        var forget = Set<UUID>()

        for (entry, reason) in plan.skipped {
            skips[reason, default: 0] += 1
            if reason == .missing || reason == .changed || reason == .outsideTrash { forget.insert(entry.id) }
        }
        for entry in plan.ready {
            if case .skip(let reason) = check(entry, processes: processes) {
                skips[reason, default: 0] += 1
                if reason != .inUse { forget.insert(entry.id) }
                continue
            }
            do {
                try remover(entry.trashedURL)
                deleted += 1
                deletedBytes += entry.sizeBytes
                forget.insert(entry.id)
            } catch {
                failed += 1
            }
        }
        ledger.remove(ids: forget)

        let after = freeSpace()
        let measured = before.flatMap { b in after.map { max(0, $0 - b) } }
        return TrashEmptyResult(
            deletedCount: deleted,
            deletedBytes: deletedBytes,
            skippedMissing: skips[.missing] ?? 0,
            skippedChanged: skips[.changed] ?? 0,
            skippedInUse: skips[.inUse] ?? 0,
            skippedOutsideTrash: skips[.outsideTrash] ?? 0,
            failedCount: failed,
            measuredFreedBytes: measured
        )
    }

    func check(_ entry: TrashLedgerEntry, processes: ProcessPathUsage?) -> TrashEmptyCheck {
        let url = entry.trashedURL
        guard isInsideTrash(url) else { return .skip(.outsideTrash) }
        guard let identity = FileIdentity.read(url) else { return .skip(.missing) }
        guard identity == entry.identity else { return .skip(.changed) }
        // Unknown process state: assume it may be in use.
        guard let processes else { return .skip(.inUse) }
        if processes.isInUse(artefact: url, project: url) { return .skip(.inUse) }
        return .ready
    }

    private func isInsideTrash(_ url: URL) -> Bool {
        let path = FilePaths.comparable(url.standardizedFileURL.path)
        let trash = FilePaths.comparable(trashDirectory.standardizedFileURL.path)
        if path.hasPrefix(trash + "/") { return true }
        // Other volumes: /Volumes/<name>/.Trashes/<uid>/…
        let components = url.standardizedFileURL.pathComponents
        guard let index = components.firstIndex(of: ".Trashes"), components.count > index + 2 else { return false }
        return components[index + 1] == String(getuid())
    }
}

/// French wording of an emptying, in the style of `TrashBatchSummary`.
public struct TrashEmptySummary: Equatable, Sendable {
    public let headline: String
    public let details: [String]

    /// Text of the confirmation step.
    public static func confirmationPrompt(for plan: TrashEmptyPlan) -> String {
        let size = ByteCountFormatter.string(fromByteCount: plan.readyBytes, countStyle: .file)
        return String(localized: "Supprimer définitivement \(plan.readyCount) élément(s) (\(size)) que Morax a mis à la Corbeille ? Cette action est irréversible. Le reste de la Corbeille n'est pas touché.")
    }

    public init(result: TrashEmptyResult) {
        let size = ByteCountFormatter.string(fromByteCount: result.deletedBytes, countStyle: .file)
        if result.deletedCount > 0 {
            var line = String(localized: "\(result.deletedCount) élément(s) supprimé(s) définitivement (\(size)).")
            if let measured = result.measuredFreedBytes {
                line += String(localized: " Espace libre gagné mesuré : \(ByteCountFormatter.string(fromByteCount: measured, countStyle: .file)).")
            }
            headline = line
        } else {
            headline = String(localized: "Aucun élément supprimé.")
        }
        var lines: [String] = []
        if result.skippedInUse > 0 {
            lines.append(String(localized: "\(result.skippedInUse) élément(s) laissé(s) : encore utilisé(s) par un processus."))
        }
        if result.skippedMissing > 0 {
            lines.append(String(localized: "\(result.skippedMissing) élément(s) ne sont plus dans la Corbeille (remis en place ou déjà vidés)."))
        }
        if result.skippedChanged > 0 {
            lines.append(String(localized: "\(result.skippedChanged) élément(s) laissé(s) : ce n'est plus ce que Morax y avait mis."))
        }
        if result.skippedOutsideTrash > 0 {
            lines.append(String(localized: "\(result.skippedOutsideTrash) élément(s) laissé(s) : hors de la Corbeille."))
        }
        if result.failedCount > 0 {
            lines.append(String(localized: "\(result.failedCount) échec(s) de suppression."))
        }
        details = lines
    }
}
