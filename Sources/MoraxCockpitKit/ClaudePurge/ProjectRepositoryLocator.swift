import Foundation

/// A git work tree found under one of the user's project folders.
public struct ProjectRepository: Sendable, Equatable {
    public let url: URL
    /// Path below its project folder, e.g. `Super Comptable/morex-comptable`.
    public let displayName: String
}

/// Finds the git work trees (main checkouts and `git worktree` siblings) that sit under
/// the usual project folders, so their ignored build output can be offered like the one
/// of Claude worktrees.
///
/// The walk stops at the first work tree on each branch, never enters hidden folders
/// (`.claude/worktrees` belongs to `ClaudeWorktreeLocator`, `.stversions` to Syncthing),
/// artifact folders or packages, and goes no deeper than `maximumDepth`.
public struct ProjectRepositoryLocator: Sendable {
    /// Levels below a project folder searched for work trees (`Projects/group/repo`).
    static let maximumDepth = 3

    let roots: [URL]

    public init(roots: [URL]) {
        self.roots = roots
    }

    public func locate() -> [ProjectRepository] {
        var seen = Set<String>()
        var repositories: [ProjectRepository] = []
        for root in roots {
            for url in Self.workTrees(under: root) where seen.insert(FilePaths.canonical(url)).inserted {
                repositories.append(ProjectRepository(url: url, displayName: Self.displayName(of: url, under: root)))
            }
        }
        return repositories.sorted { $0.url.path < $1.url.path }
    }

    static func workTrees(under root: URL) -> [URL] {
        var found: [URL] = []
        var pending: [(url: URL, depth: Int)] = [(root, 0)]
        while let (folder, depth) = pending.popLast() {
            if isWorkTree(folder) {
                found.append(folder)
                continue
            }
            guard depth < maximumDepth else { continue }
            let children = (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for child in children where isSearchable(child) {
                pending.append((child, depth + 1))
            }
        }
        return found
    }

    /// A `.git` folder (main checkout) or file (linked worktree) marks a work tree.
    private static func isWorkTree(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path)
    }

    private static func isSearchable(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]),
              values.isDirectory == true,
              values.isPackage != true,
              values.isSymbolicLink != true else { return false }
        return !BuildArtifactFinder.artifactFolderNames.contains(url.lastPathComponent)
    }

    private static func displayName(of url: URL, under root: URL) -> String {
        let rootPath = FilePaths.canonical(root)
        let path = FilePaths.canonical(url)
        guard path.hasPrefix(rootPath + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(rootPath.count + 1))
    }
}
