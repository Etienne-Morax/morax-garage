import Foundation

/// What happened to one item of a trash request.
public enum TrashItemOutcome: String, Sendable, Equatable {
    /// Moved to the Trash: still on disk until the Trash is emptied.
    case trashed
    /// Already gone when the batch reached it (removed since the scan).
    case missing
    /// Refused by SafetyGate.
    case blocked
    /// The move itself failed.
    case failed
}

public struct TrashItemResult: Sendable, Equatable {
    public let sourceURL: URL
    public let trashedURL: URL?
    public let sizeBytes: Int64
    public let isSuccess: Bool
    public let error: String?
    public let outcome: TrashItemOutcome
}

public struct TrashBatchResult: Sendable, Equatable {
    public let attemptedCount: Int
    public let succeededCount: Int
    /// Every item not moved: `missingCount + blockedCount + failedCount`.
    public let skippedCount: Int
    /// Bytes moved to the Trash. They are freed only once the Trash is emptied.
    public let totalReclaimedBytes: Int64
    public let items: [TrashItemResult]
    public let errors: [String]
    /// Items already gone when the batch reached them.
    public let missingCount: Int
    /// Items SafetyGate refused.
    public let blockedCount: Int
    /// Items left because a session or a process started using them since the scan.
    public let inUseCount: Int

    /// Items whose move failed for another reason.
    public var failedCount: Int {
        max(0, skippedCount - missingCount - blockedCount - inUseCount)
    }

    public init(
        attemptedCount: Int,
        succeededCount: Int,
        skippedCount: Int,
        totalReclaimedBytes: Int64,
        items: [TrashItemResult],
        errors: [String],
        missingCount: Int = 0,
        blockedCount: Int = 0,
        inUseCount: Int = 0
    ) {
        self.attemptedCount = attemptedCount
        self.succeededCount = succeededCount
        self.skippedCount = skippedCount
        self.totalReclaimedBytes = totalReclaimedBytes
        self.items = items
        self.errors = errors
        self.missingCount = missingCount
        self.blockedCount = blockedCount
        self.inUseCount = inUseCount
    }

    /// This result plus `count` items left out before the batch because they were in use.
    public func addingInUse(_ count: Int) -> TrashBatchResult {
        guard count > 0 else { return self }
        return TrashBatchResult(
            attemptedCount: attemptedCount + count,
            succeededCount: succeededCount,
            skippedCount: skippedCount + count,
            totalReclaimedBytes: totalReclaimedBytes,
            items: items,
            errors: errors,
            missingCount: missingCount,
            blockedCount: blockedCount,
            inUseCount: inUseCount + count
        )
    }
}

/// One item of a trash batch, validated against its own containment root.
public struct TrashRequest: Sendable, Equatable {
    public let url: URL
    /// Directory the item must still resolve inside; `nil` skips the containment check.
    public let scanRoot: URL?

    public init(url: URL, scanRoot: URL?) {
        self.url = url
        self.scanRoot = scanRoot
    }
}

public final class TrashService: Sendable {
    /// Production service: the system Trash, every move recorded in the Morax ledger.
    public static let shared = TrashService(ledger: .shared)

    /// Moves one item to the Trash and returns where it landed.
    public typealias FileTrasher = @Sendable (URL) throws -> URL?

    /// Production trasher: `FileManager.trashItem`, the only removal primitive allowed.
    public static let systemTrasher: FileTrasher = { url in
        var resultingURL: NSURL? = nil
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        return resultingURL as URL?
    }

    private let operationLog: OperationLog
    private let fileTrasher: FileTrasher
    private let ledger: MoraxTrashLedger?

    /// - Parameters:
    ///   - fileTrasher: injection point for tests, so fixtures never reach the user's Trash.
    ///   - ledger: where each move is recorded, the only items Morax may later empty;
    ///     `nil` records nothing.
    public init(operationLog: OperationLog = .shared, fileTrasher: FileTrasher? = nil, ledger: MoraxTrashLedger? = nil) {
        self.operationLog = operationLog
        self.fileTrasher = fileTrasher ?? Self.systemTrasher
        self.ledger = ledger
    }
    
    private var fileManager: FileManager {
        FileManager.default
    }
    
    /// Trashes a single file safely through SafetyGate and FileManager.trashItem.
    public func trashItem(url: URL, scanRoot: URL? = nil) throws -> TrashItemResult {
        // An item removed since the scan is not a failure: report it apart.
        // `attributesOfItem` does not follow links, so a dangling link still counts as present.
        guard (try? fileManager.attributesOfItem(atPath: url.path)) != nil else {
            operationLog.append(entry: OperationLogEntry(
                absolutePath: url.path,
                action: "trash",
                outcome: "missing",
                details: "Already gone since the scan"
            ))
            return TrashItemResult(
                sourceURL: url,
                trashedURL: nil,
                sizeBytes: 0,
                isSuccess: false,
                // Single-item callers (model removal) still see that nothing moved.
                error: "Already gone since the scan.",
                outcome: .missing
            )
        }

        // TOCTOU validation immediately before trashing
        do {
            try SafetyGate.validateForTrash(url: url, scanRoot: scanRoot)
        } catch {
            operationLog.append(entry: OperationLogEntry(
                absolutePath: url.path,
                action: "trash",
                outcome: "blocked",
                details: error.localizedDescription,
                isError: true
            ))
            throw error
        }
        
        let size = calculateSize(url: url)

        do {
            // Rule 1: Always FileManager.trashItem (through the injected trasher)
            let trashed = try fileTrasher(url)
            if let ledger, let trashed {
                ledger.record(originalURL: url, trashedURL: trashed, sizeBytes: size)
            }
            operationLog.append(entry: OperationLogEntry(
                absolutePath: url.path,
                action: "trash",
                outcome: "success",
                details: "trashedTo=\(trashed?.path ?? "Trash") sizeBytes=\(size)"
            ))
            
            return TrashItemResult(
                sourceURL: url,
                trashedURL: trashed,
                sizeBytes: size,
                isSuccess: true,
                error: nil,
                outcome: .trashed
            )
        } catch {
            operationLog.append(entry: OperationLogEntry(
                absolutePath: url.path,
                action: "trash",
                outcome: "failed",
                details: error.localizedDescription,
                isError: true
            ))
            return TrashItemResult(
                sourceURL: url,
                trashedURL: nil,
                sizeBytes: size,
                isSuccess: false,
                error: error.localizedDescription,
                outcome: .failed
            )
        }
    }
    
    /// Trashes a batch of files in chunks of 5,000, honoring Task cancellation.
    ///
    /// The whole batch is validated up front against `scanRoot`: one refused item aborts it.
    public func trashBatch(
        urls: [URL],
        scanRoot: URL? = nil,
        progressHandler: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> TrashBatchResult {
        try logBatchValidationFailure(itemCount: urls.count) {
            try SafetyGate.validateBatch(urls: urls, scanRoot: scanRoot)
        }
        let requests = urls.map { TrashRequest(url: $0, scanRoot: scanRoot) }
        return try processBatch(requests, progressHandler: progressHandler)
    }

    /// Trashes a batch where every item carries its own containment root.
    ///
    /// Only the batch-wide caps abort the call; `allowLargeBatch` lifts the size cap (the
    /// item cap always applies). Each item is then validated on its own immediately before
    /// trashing; a refused item is reported as skipped (with its error) and the rest of
    /// the batch proceeds.
    public func trashBatch(
        requests: [TrashRequest],
        allowLargeBatch: Bool = false,
        progressHandler: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> TrashBatchResult {
        try logBatchValidationFailure(itemCount: requests.count) {
            try SafetyGate.validateBatchLimits(urls: requests.map(\.url), allowLargeBatch: allowLargeBatch)
        }
        return try processBatch(requests, progressHandler: progressHandler)
    }

    private func logBatchValidationFailure(itemCount: Int, validate: () throws -> Void) throws {
        do {
            try validate()
        } catch {
            operationLog.append(entry: OperationLogEntry(
                absolutePath: "batch(\(itemCount)_items)",
                action: "trash",
                outcome: "blocked",
                details: error.localizedDescription,
                isError: true
            ))
            throw error
        }
    }

    private func processBatch(
        _ requests: [TrashRequest],
        progressHandler: (@Sendable (Int, Int) -> Void)?
    ) throws -> TrashBatchResult {
        var results: [TrashItemResult] = []
        var errors: [String] = []
        var succeededCount = 0
        var skippedCount = 0
        var missingCount = 0
        var blockedCount = 0
        var totalReclaimed: Int64 = 0
        
        let chunkSize = 5_000
        let chunks = stride(from: 0, to: requests.count, by: chunkSize).map {
            Array(requests[$0..<min($0 + chunkSize, requests.count)])
        }

        var processedSoFar = 0

        for chunk in chunks {
            try Task.checkCancellation()

            for request in chunk {
                try Task.checkCancellation()
                let url = request.url

                do {
                    let result = try trashItem(url: url, scanRoot: request.scanRoot)
                    results.append(result)
                    switch result.outcome {
                    case .trashed:
                        succeededCount += 1
                        totalReclaimed += result.sizeBytes
                    case .missing:
                        skippedCount += 1
                        missingCount += 1
                    case .blocked, .failed:
                        skippedCount += 1
                        if let err = result.error {
                            errors.append("\(url.path): \(err)")
                        }
                    }
                } catch {
                    skippedCount += 1
                    if error is SafetyGateError {
                        blockedCount += 1
                    }
                    errors.append("\(url.path): \(error.localizedDescription)")
                }
                
                processedSoFar += 1
                progressHandler?(processedSoFar, requests.count)
            }
        }

        return TrashBatchResult(
            attemptedCount: requests.count,
            succeededCount: succeededCount,
            skippedCount: skippedCount,
            totalReclaimedBytes: totalReclaimed,
            items: results,
            errors: errors,
            missingCount: missingCount,
            blockedCount: blockedCount
        )
    }
    
    /// Computes recursive size of a file or directory on disk
    public func calculateSize(url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return 0
        }
        
        if !isDir.boolValue {
            if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int64 {
                return size
            }
            return 0
        }
        
        var totalSize: Int64 = 0
        let resourceKeys: Set<URLResourceKey> = [.fileSizeKey, .totalFileAllocatedSizeKey, .isDirectoryKey]
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: resourceKeys),
                  let isDirectory = values.isDirectory,
                  !isDirectory else {
                continue
            }
            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            totalSize += size
        }
        return totalSize
    }
}
