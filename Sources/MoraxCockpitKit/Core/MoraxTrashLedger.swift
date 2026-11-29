import Darwin
import Foundation

/// Identity of a file system item, read without following links: the same item keeps
/// it when moved within a volume, a different item put at the same path does not.
public struct FileIdentity: Codable, Sendable, Equatable {
    public let device: Int64
    public let inode: UInt64
    public let isDirectory: Bool

    public init(device: Int64, inode: UInt64, isDirectory: Bool) {
        self.device = device
        self.inode = inode
        self.isDirectory = isDirectory
    }

    /// `nil` when nothing is at `url` (or it cannot be read).
    public static func read(_ url: URL) -> FileIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileIdentity(
            device: Int64(info.st_dev),
            inode: UInt64(info.st_ino),
            isDirectory: (info.st_mode & S_IFMT) == S_IFDIR
        )
    }
}

/// One item Morax itself moved to the Trash.
public struct TrashLedgerEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let originalPath: String
    /// Where `FileManager.trashItem` put it.
    public let trashedPath: String
    public let sizeBytes: Int64
    public let trashedAt: Date
    /// Identity of the item as it sat in the Trash right after the move.
    public let identity: FileIdentity

    public init(id: UUID = UUID(), originalPath: String, trashedPath: String, sizeBytes: Int64, trashedAt: Date, identity: FileIdentity) {
        self.id = id
        self.originalPath = originalPath
        self.trashedPath = trashedPath
        self.sizeBytes = sizeBytes
        self.trashedAt = trashedAt
        self.identity = identity
    }

    public var trashedURL: URL { URL(fileURLWithPath: trashedPath) }
}

/// Persistent list of what Morax put in the Trash: the only items it may ever empty.
///
/// Items trashed before the ledger existed are not in it and are never added later:
/// Morax cannot prove it put them there.
public final class MoraxTrashLedger: @unchecked Sendable {
    public static let shared = MoraxTrashLedger(
        fileURL: CachedScanStore<FileItem>.defaultDirectory.appendingPathComponent("trash_ledger.json")
    )

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func entries() -> [TrashLedgerEntry] {
        lock.withLock { readUnlocked() ?? [] }
    }

    /// Records an item just moved to the Trash. Returns `false` when its identity cannot
    /// be read: such an item is never recorded, so never emptied.
    @discardableResult
    public func record(originalURL: URL, trashedURL: URL, sizeBytes: Int64, at date: Date = Date()) -> Bool {
        guard let identity = FileIdentity.read(trashedURL) else { return false }
        let entry = TrashLedgerEntry(
            originalPath: originalURL.path,
            trashedPath: trashedURL.path,
            sizeBytes: sizeBytes,
            trashedAt: date,
            identity: identity
        )
        return lock.withLock {
            // An unreadable ledger is never overwritten: its entries would be lost.
            guard var all = readUnlocked() else { return false }
            all.append(entry)
            return writeUnlocked(all)
        }
    }

    /// Forgets entries, after they were deleted or can no longer be trusted.
    public func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        lock.withLock {
            guard let all = readUnlocked() else { return }
            let kept = all.filter { !ids.contains($0.id) }
            _ = writeUnlocked(kept)
        }
    }

    /// `[]` when there is no ledger yet, `nil` when one exists but cannot be read.
    private func readUnlocked() -> [TrashLedgerEntry]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([TrashLedgerEntry].self, from: data)
    }

    private func writeUnlocked(_ entries: [TrashLedgerEntry]) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
