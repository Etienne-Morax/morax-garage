import Foundation

/// A git worktree Claude Code made for a session, at `<repository>/.claude/worktrees/<name>`.
public struct ClaudeWorktree: Sendable, Equatable {
    public enum Lease: Sendable, Equatable {
        /// Kept ready by the Claude app for a future session: nobody works in it.
        case pool
        /// Held by a session, running or not.
        case session
        /// Missing from the Claude app's registry: made by a subagent or the CLI.
        case unregistered
    }

    public let url: URL
    public let lease: Lease

    /// `<repository>/<worktree>`, e.g. `morax-os/remediation-22cf77`.
    public var displayName: String {
        let repository = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return "\(repository.lastPathComponent)/\(url.lastPathComponent)"
    }
}

/// Finds Claude-made worktrees: those the Claude app registers in `git-worktrees.json`,
/// their unregistered siblings (subagent and CLI worktrees), and the `.claude/worktrees`
/// folders of the usual project roots, so CLI-only setups are covered too.
///
/// The registry belongs to the Claude app and is only read. Its entries are validated: a
/// path counts only if it sits directly inside a `.claude/worktrees` folder.
public struct ClaudeWorktreeLocator: Sendable {
    public static var defaultRegistryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/git-worktrees.json")
    }

    let registryURL: URL
    let fallbackProjectRoots: [URL]

    public init(registryURL: URL = Self.defaultRegistryURL, fallbackProjectRoots: [URL] = DevArtefactScanner.defaultProjectRoots) {
        self.registryURL = registryURL
        self.fallbackProjectRoots = fallbackProjectRoots
    }

    public func locate() -> [ClaudeWorktree] {
        let registry = ClaudeWorktreeRegistry.load(from: registryURL)
        var folders = registry.worktreeFolders
        for root in fallbackProjectRoots {
            folders.formUnion(Self.worktreeFolders(underProjectRoot: root))
        }

        var seen = Set<String>()
        var worktrees: [ClaudeWorktree] = []
        for folder in folders.sorted() {
            for candidate in Self.worktreeCandidates(in: URL(fileURLWithPath: folder)) {
                let key = FilePaths.canonical(candidate)
                guard seen.insert(key).inserted else { continue }
                worktrees.append(ClaudeWorktree(url: candidate, lease: registry.leases[key] ?? .unregistered))
            }
        }
        return worktrees.sorted { $0.url.path < $1.url.path }
    }

    /// The folder holding the worktree at `path`, if that folder is a `.claude/worktrees` one.
    static func claudeWorktreesFolder(ofWorktreeAt path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        let folder = url.deletingLastPathComponent()
        return isClaudeWorktreesFolder(folder.path) ? folder.path : nil
    }

    static func isClaudeWorktreesFolder(_ path: String) -> Bool {
        let components = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        return components.count >= 3 && components.suffix(2) == [".claude", "worktrees"]
    }

    private static func worktreeFolders(underProjectRoot root: URL) -> Set<String> {
        let projects = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var folders = Set<String>()
        for project in projects {
            let folder = project.appendingPathComponent(".claude/worktrees")
            if FilePaths.isDirectory(folder) {
                folders.insert(folder.standardizedFileURL.path)
            }
        }
        return folders
    }

    /// Real folders (not links) directly inside `folder` that carry a `.git` marker, spelled
    /// from `folder` so paths keep the form sessions used as their working directory.
    private static func worktreeCandidates(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names
            .filter { !$0.hasPrefix(".") }
            .map { folder.appendingPathComponent($0) }
            .filter { entry in
                FilePaths.isDirectory(entry)
                    && FileManager.default.fileExists(atPath: entry.appendingPathComponent(".git").path)
            }
    }
}

/// What the purge reads from the Claude app's `git-worktrees.json`.
struct ClaudeWorktreeRegistry {
    /// Lease per canonical worktree path.
    var leases: [String: ClaudeWorktree.Lease] = [:]
    /// `.claude/worktrees` folders the registry points at.
    var worktreeFolders: Set<String> = []

    static func load(from url: URL) -> ClaudeWorktreeRegistry {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else {
            return ClaudeWorktreeRegistry()
        }
        var registry = ClaudeWorktreeRegistry()
        if let entries = root["worktrees"] as? [String: Any] {
            for case let entry as [String: Any] in entries.values {
                registry.record(entry)
            }
        }
        if let collector = root["untrackedDirGc"] as? [String: Any],
           let roots = collector["roots"] as? [String: Any] {
            for path in roots.keys where path.hasPrefix("/") && ClaudeWorktreeLocator.isClaudeWorktreesFolder(path) {
                registry.worktreeFolders.insert(URL(fileURLWithPath: path).standardizedFileURL.path)
            }
        }
        return registry
    }

    private mutating func record(_ entry: [String: Any]) {
        guard let path = entry["path"] as? String,
              let folder = ClaudeWorktreeLocator.claudeWorktreesFolder(ofWorktreeAt: path) else { return }
        worktreeFolders.insert(folder)
        // Only an explicit `null` lease means "kept ready": an unknown shape counts as held.
        let lease: ClaudeWorktree.Lease = entry["leasedBy"] is NSNull ? .pool : .session
        leases[FilePaths.canonical(URL(fileURLWithPath: path))] = lease
    }
}

/// Path helpers shared by the purge: comparisons happen on `realpath(3)` output, the form
/// `lsof` reports (`/private/var/...`, never `/var/...`).
enum FilePaths {
    static func canonical(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Spelling-insensitive form for comparisons: APFS ignores case, and a path may come
    /// precomposed or decomposed.
    static func comparable(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func isSameOrInside(_ path: String, _ ancestor: String) -> Bool {
        path == ancestor || path.hasPrefix(ancestor.hasSuffix("/") ? ancestor : ancestor + "/")
    }

    /// True for a real directory; a symbolic link to one is not.
    static func isDirectory(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeDirectory
    }

    static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
