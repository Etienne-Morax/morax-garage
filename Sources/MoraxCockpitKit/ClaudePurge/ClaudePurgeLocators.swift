import Foundation

/// Finds Claude Code CLI binaries an update has replaced.
///
/// The native installer keeps every downloaded version under
/// `~/.local/share/claude/versions` and points `~/.local/bin/claude` at the one in use.
/// The version the launcher resolves to and the most recent one (an update not switched
/// to yet) are always kept; without a resolvable launcher nothing is offered.
public struct ClaudeCodeVersionsLocator: Sendable {
    public static var standard: ClaudeCodeVersionsLocator {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ClaudeCodeVersionsLocator(
            versionsDirectory: home.appendingPathComponent(".local/share/claude/versions"),
            launcher: home.appendingPathComponent(".local/bin/claude")
        )
    }

    let versionsDirectory: URL
    let launcher: URL

    public init(versionsDirectory: URL, launcher: URL) {
        self.versionsDirectory = versionsDirectory
        self.launcher = launcher
    }

    public func staleVersions() -> [URL] {
        guard let current = currentVersionPath() else { return [] }
        let entries = ((try? FileManager.default.contentsOfDirectory(
            at: versionsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []).filter { !Self.isSymbolicLink($0) }
        let newest = entries.max { modificationDate($0) < modificationDate($1) }
        let kept = Set([current, newest.map(FilePaths.canonical)].compactMap { $0 })
        return entries
            .filter { !kept.contains(FilePaths.canonical($0)) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Canonical path of the versions-folder entry the launcher runs, if any.
    private func currentVersionPath() -> String? {
        let folder = FilePaths.canonical(versionsDirectory)
        let resolved = FilePaths.canonical(launcher)
        guard resolved.hasPrefix(folder + "/") else { return nil }
        guard let entry = resolved.dropFirst(folder.count + 1).split(separator: "/").first else { return nil }
        return "\(folder)/\(entry)"
    }

    private func modificationDate(_ url: URL) -> Date {
        FilePaths.modificationDate(of: url) ?? .distantPast
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeSymbolicLink
    }
}

/// Top-level entries of a folder that nothing has touched for a while.
enum StaleEntriesLocator {
    /// Entries of `folder` (links excluded) with no file or folder modified since `cutoff`.
    static func staleEntries(in folder: URL, untouchedSince cutoff: Date) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return entries
            .filter { entry in
                guard let type = (try? FileManager.default.attributesOfItem(atPath: entry.path))?[.type] as? FileAttributeType,
                      type != .typeSymbolicLink else { return false }
                return !hasActivity(in: entry, since: cutoff)
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Latest modification date of `url` and everything below it.
    static func newestModificationDate(of url: URL) -> Date? {
        var newest = FilePaths.modificationDate(of: url)
        forEachDescendant(of: url) { date in
            if date > (newest ?? .distantPast) { newest = date }
            return true
        }
        return newest
    }

    /// Stops walking at the first item modified since `cutoff`.
    static func hasActivity(in url: URL, since cutoff: Date) -> Bool {
        if let date = FilePaths.modificationDate(of: url), date >= cutoff { return true }
        var found = false
        forEachDescendant(of: url) { date in
            found = date >= cutoff
            return !found
        }
        return found
    }

    /// Calls `visit` with each descendant's modification date until it returns `false`.
    private static func forEachDescendant(of url: URL, _ visit: (Date) -> Bool) {
        guard FilePaths.isDirectory(url),
              let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: []
              ) else { return }
        for case let item as URL in enumerator {
            guard let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { continue }
            if !visit(date) { return }
        }
    }
}
