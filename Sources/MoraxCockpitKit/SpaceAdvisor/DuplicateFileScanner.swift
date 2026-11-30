import CryptoKit
import Darwin
import Foundation

/// Multi-tier duplicate file scanner (Inode dedup -> Exact Byte Size -> Partial 64KB+64KB SHA-256 -> Full 1MB-streamed SHA-256).
/// Inspired by DiskCleaner & DiskSweep, while respecting `SF_DATALESS` so cloud placeholders are never materialized.
public struct DuplicateFileScanner: Sendable {
    public var minFileBytes: Int64
    public var maxGroups: Int

    private static let sfDataless: UInt32 = 0x4000_0000
    private static let partialSampleBytes = 64 * 1024
    private static let fullChunkBytes = 1024 * 1024

    /// Every duplicate row is reviewed one by one, never picked by a select-all button.
    ///
    /// Identical bytes say nothing about who points at a copy: a tool's bundled binary,
    /// an app's model files or a render a project references would all break if the
    /// "extra" copy went, so none of them is rebuildable.
    public static let duplicateTier: RiskTier = .destructive
    public static var duplicateReason: String { String(localized: "Fichiers identiques (SHA-256 vérifié), mais une application, un catalogue ou un projet peut pointer vers cette copie précise : à vérifier une par une.") }
    static let suggestionIDPrefix = "dup_"

    /// Folders whose files belong to an installed tool, never a user's duplicates.
    static let dependencyFolderNames: Set<String> = [
        "node_modules", "site-packages", ".venv", "venv", ".git", ".build", "DerivedData"
    ]

    /// Applies the current tiering to duplicates cached by an older version.
    public static func reclassifyCachedSuggestions(_ items: [SpaceSuggestion]) -> [SpaceSuggestion] {
        items.compactMap { item in
            guard item.id.hasPrefix(suggestionIDPrefix) else { return item }
            let urls = item.urls.filter { !isInsideDependencyFolder($0) }
            guard !urls.isEmpty else { return nil }
            return SpaceSuggestion(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                source: item.source,
                sizeBytes: urls.count == item.urls.count ? item.sizeBytes : item.sizeBytes / Int64(item.urls.count) * Int64(urls.count),
                itemCount: urls.count,
                riskTier: duplicateTier,
                riskReason: duplicateReason,
                impactScore: item.impactScore,
                urls: urls,
                actionKind: item.actionKind,
                targetTabID: item.targetTabID,
                lastModifiedDate: item.lastModifiedDate,
                isSelected: false
            )
        }
    }

    static func isInsideDependencyFolder(_ url: URL) -> Bool {
        url.pathComponents.contains { dependencyFolderNames.contains($0) }
    }

    public init(
        minFileBytes: Int64 = 20 * 1024 * 1024,
        maxGroups: Int = 25
    ) {
        self.minFileBytes = minFileBytes
        self.maxGroups = maxGroups
    }

    public func scan(storageRoot: StorageNode) -> [SpaceSuggestion] {
        let homeLibrary = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library")
            .standardizedFileURL.path
        let homeTrash = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash")
            .standardizedFileURL.path

        var stack: [StorageNode] = [storageRoot]
        var candidates: [CandidateFile] = []

        while let node = stack.popLast() {
            if node.isAggregate || node.isCloudPlaceholder || node.isSymlink {
                continue
            }

            let stdURL = node.url.standardizedFileURL
            let path = stdURL.path

            if node.isDirectory {
                if shouldSkipDirectoryPath(path, homeLibrary: homeLibrary, homeTrash: homeTrash)
                    || node.isPackage
                    || Self.dependencyFolderNames.contains(stdURL.lastPathComponent) {
                    continue
                }
                for child in node.children {
                    stack.append(child)
                }
            } else if node.allocatedSizeBytes >= minFileBytes {
                candidates.append(CandidateFile(
                    url: stdURL,
                    allocatedSize: node.allocatedSizeBytes,
                    modifiedDate: node.modifiedDate
                ))
            }
        }

        return findDuplicates(candidates: candidates)
    }

    public func scan(directories: [URL]) -> [SpaceSuggestion] {
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        var candidates: [CandidateFile] = []
        for directory in directories {
            guard fm.fileExists(atPath: directory.path),
                  let enumerator = fm.enumerator(
                    at: directory,
                    includingPropertiesForKeys: Array(resourceKeys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                  ) else {
                continue
            }

            for case let fileURL as URL in enumerator {
                if Self.dependencyFolderNames.contains(fileURL.lastPathComponent) {
                    enumerator.skipDescendants()
                    continue
                }
                guard let values = try? fileURL.resourceValues(forKeys: resourceKeys),
                      values.isRegularFile == true,
                      values.isSymbolicLink != true else {
                    continue
                }
                let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                guard size >= minFileBytes else { continue }
                candidates.append(CandidateFile(
                    url: fileURL.standardizedFileURL,
                    allocatedSize: size,
                    modifiedDate: values.contentModificationDate ?? Date()
                ))
            }
        }

        return findDuplicates(candidates: candidates)
    }

    // MARK: - 3-Tier Hashing Pipeline

    private struct CandidateFile {
        let url: URL
        let allocatedSize: Int64
        let modifiedDate: Date
    }

    private struct VerifiedCandidate {
        let url: URL
        let exactSize: Int64
        let allocatedOrLogicalSize: Int64
        let modifiedDate: Date
    }

    private struct InodeKey: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    private func findDuplicates(candidates: [CandidateFile]) -> [SpaceSuggestion] {
        var seenInodes = Set<InodeKey>()
        var seenPaths = Set<String>()
        var sizeBuckets: [Int64: [VerifiedCandidate]] = [:]

        // Tier 1: lstat check (dedup hardlinks by inode, skip dataless cloud files, group by exact st_size)
        for candidate in candidates {
            let stdURL = candidate.url.standardizedFileURL
            guard seenPaths.insert(stdURL.path).inserted else { continue }

            var st = stat()
            guard Darwin.lstat(stdURL.path, &st) == 0 else { continue }
            guard (st.st_mode & S_IFMT) == S_IFREG else { continue }
            guard (st.st_flags & Self.sfDataless) == 0 else { continue }

            let exactSize = Int64(st.st_size)
            guard exactSize >= minFileBytes else { continue }

            let inodeKey = InodeKey(dev: st.st_dev, ino: st.st_ino)
            guard seenInodes.insert(inodeKey).inserted else { continue }

            let reportedSize = candidate.allocatedSize > 0 ? candidate.allocatedSize : exactSize
            sizeBuckets[exactSize, default: []].append(VerifiedCandidate(
                url: stdURL,
                exactSize: exactSize,
                allocatedOrLogicalSize: reportedSize,
                modifiedDate: candidate.modifiedDate
            ))
        }

        // Tier 2: Partial SHA-256 (first 64 KB + last 64 KB)
        var partialBuckets: [String: [VerifiedCandidate]] = [:]
        for (size, group) in sizeBuckets where group.count >= 2 {
            for entry in group {
                guard let partialDigest = partialSHA256(url: entry.url, fileSize: size) else { continue }
                partialBuckets["\(size)_\(partialDigest)", default: []].append(entry)
            }
        }

        // Tier 3: Full SHA-256 (streamed in 1 MB chunks)
        var fullBuckets: [String: [VerifiedCandidate]] = [:]
        for (_, group) in partialBuckets where group.count >= 2 {
            for entry in group {
                guard let fullDigest = fullSHA256(url: entry.url) else { continue }
                fullBuckets[fullDigest, default: []].append(entry)
            }
        }

        // Build suggestions keeping 1 deterministic original copy intact
        let downloadsPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads")
            .standardizedFileURL.path

        var suggestions: [SpaceSuggestion] = []
        for (digest, group) in fullBuckets where group.count >= 2 {
            let sorted = group.sorted { lhs, rhs in
                let lhsDownloads = lhs.url.path == downloadsPath || lhs.url.path.hasPrefix(downloadsPath + "/")
                let rhsDownloads = rhs.url.path == downloadsPath || rhs.url.path.hasPrefix(downloadsPath + "/")
                if lhsDownloads != rhsDownloads {
                    return !lhsDownloads && rhsDownloads
                }
                if lhs.modifiedDate != rhs.modifiedDate {
                    return lhs.modifiedDate < rhs.modifiedDate
                }
                if lhs.url.path.count != rhs.url.path.count {
                    return lhs.url.path.count < rhs.url.path.count
                }
                return lhs.url.path < rhs.url.path
            }

            guard let kept = sorted.first else { continue }
            let removable = sorted.dropFirst().filter {
                (try? SafetyGate.validateForTrash(url: $0.url)) != nil
            }
            guard !removable.isEmpty else { continue }

            let reclaimable = removable.reduce(Int64(0)) { $0 + $1.allocatedOrLogicalSize }
            suggestions.append(SpaceSuggestion(
                id: "\(Self.suggestionIDPrefix)\(digest.prefix(16))",
                title: String(localized: "Doublon : \(kept.url.lastPathComponent)"),
                subtitle: String(localized: "\(removable.count) copie(s) en trop • Conservé : \(kept.url.path)"),
                source: .duplicates,
                sizeBytes: reclaimable,
                itemCount: removable.count,
                riskTier: Self.duplicateTier,
                riskReason: Self.duplicateReason,
                urls: removable.map(\.url),
                actionKind: .trashURLs,
                targetTabID: "storageMap",
                lastModifiedDate: removable.map(\.modifiedDate).max()
            ))
        }

        return Array(suggestions.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(maxGroups))
    }

    private func partialSHA256(url: URL, fileSize: Int64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        let sampleLen = Int64(Self.partialSampleBytes)

        if fileSize <= sampleLen * 2 {
            guard let data = try? handle.readToEnd() else { return nil }
            hasher.update(data: data)
        } else {
            guard let head = try? handle.read(upToCount: Self.partialSampleBytes) else { return nil }
            hasher.update(data: head)
            do {
                try handle.seek(toOffset: UInt64(fileSize - sampleLen))
                if let tail = try handle.read(upToCount: Self.partialSampleBytes) {
                    hasher.update(data: tail)
                }
            } catch {
                return nil
            }
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func fullSHA256(url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            do {
                guard let chunk = try handle.read(upToCount: Self.fullChunkBytes), !chunk.isEmpty else {
                    break
                }
                hasher.update(data: chunk)
            } catch {
                return nil
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func shouldSkipDirectoryPath(_ path: String, homeLibrary: String, homeTrash: String) -> Bool {
        if path == "/System" || path.hasPrefix("/System/") { return true }
        if path == "/Library" || path.hasPrefix("/Library/") { return true }
        if path == "/Applications" || path.hasPrefix("/Applications/") { return true }
        if path == homeLibrary || path.hasPrefix(homeLibrary + "/") { return true }
        if path == homeTrash || path.hasPrefix(homeTrash + "/") { return true }
        return false
    }
}
