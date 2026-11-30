import Foundation

public enum PermanentRemoverError: Error, Equatable, LocalizedError {
    case missing(String)
    case symbolicLink(String)
    case outsideAllowedRoot(String)
    case refusedBySafetyGate(String)
    case deletionFailed(String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .missing: return String(localized: "Introuvable : déjà supprimé ?")
        case .symbolicLink: return String(localized: "Lien symbolique : jamais suivi ni supprimé.")
        case .outsideAllowedRoot: return String(localized: "Hors du dossier autorisé : refusé.")
        case .refusedBySafetyGate(let reason): return String(localized: "Chemin protégé : \(reason)")
        case .deletionFailed(_, let reason): return String(localized: "Suppression incomplète : \(reason)")
        }
    }
}

/// Deletes for good, bypassing the Trash: the one exception to spec rule 1, reserved to the
/// « Libérer l'espace » purge of Claude Code leftovers that rebuild on their own.
///
/// The caller proves an item is such a leftover. This type only proves the path is safe:
/// it exists and is not a symbolic link, it sits strictly inside `root` once every parent
/// link is resolved, and SafetyGate accepts it. A folder is first renamed to a
/// `.morax-purge-*` sibling, so it disappears at once and is never seen half-deleted.
/// Every outcome lands in the operation log.
public struct PermanentRemover: Sendable {
    private let operationLog: OperationLog

    public init(operationLog: OperationLog = .shared) {
        self.operationLog = operationLog
    }

    public func remove(_ url: URL, within root: URL) throws {
        do {
            let validated = try validate(url, within: root)
            try delete(validated)
            log(url, outcome: "success", details: "permanent")
        } catch let error as PermanentRemoverError {
            log(url, outcome: "blocked", details: error.errorDescription ?? "\(error)", isError: true)
            throw error
        }
    }

    /// The real location of `url`, after every check passed.
    private func validate(_ url: URL, within root: URL) throws -> URL {
        let standardized = url.standardizedFileURL
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: standardized.path) else {
            throw PermanentRemoverError.missing(url.path)
        }
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            throw PermanentRemoverError.symbolicLink(url.path)
        }

        let rootPath = FilePaths.canonical(root)
        let parentPath = FilePaths.canonical(standardized.deletingLastPathComponent())
        let realPath = "\(parentPath)/\(standardized.lastPathComponent)"
        guard realPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else {
            throw PermanentRemoverError.outsideAllowedRoot(url.path)
        }

        let real = URL(fileURLWithPath: realPath)
        do {
            try SafetyGate.validateForTrash(url: real)
        } catch {
            throw PermanentRemoverError.refusedBySafetyGate(error.localizedDescription)
        }
        return real
    }

    private func delete(_ url: URL) throws {
        let fileManager = FileManager.default
        guard FilePaths.isDirectory(url) else {
            try remove(url, reportedAs: url)
            return
        }
        let tombstone = url.deletingLastPathComponent()
            .appendingPathComponent("\(BuildArtifactFinder.tombstonePrefix)\(UUID().uuidString)")
        do {
            try fileManager.moveItem(at: url, to: tombstone)
        } catch {
            throw PermanentRemoverError.deletionFailed(url.path, reason: error.localizedDescription)
        }
        try remove(tombstone, reportedAs: url)
    }

    private func remove(_ url: URL, reportedAs original: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw PermanentRemoverError.deletionFailed(original.path, reason: error.localizedDescription)
        }
    }

    private func log(_ url: URL, outcome: String, details: String, isError: Bool = false) {
        operationLog.append(entry: OperationLogEntry(
            absolutePath: url.path,
            action: "delete",
            outcome: outcome,
            details: details,
            isError: isError
        ))
    }
}
