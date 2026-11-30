import Foundation

/// The folders scanned for the user's code projects (build output, dependencies,
/// Claude worktrees). Until the user edits the list, the built-in candidates that
/// exist on this Mac are used; once edited, exactly the saved list is used.
public struct ProjectRootsStore: @unchecked Sendable {
    /// UserDefaults key of the saved list (absolute paths). Absent until the user edits it.
    public static let defaultsKey = "morax_project_roots"

    /// Usual project folders, relative to the home folder.
    public static let builtInRelativePaths = [
        "Projects",
        "GitHub",
        "dev",
        "Developer",
        "Documents/Claude/Projects"
    ]

    private let defaults: UserDefaults
    private let homeDirectory: URL
    private let fileExists: @Sendable (String) -> Bool

    public init(
        defaults: UserDefaults = .standard,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.defaults = defaults
        self.homeDirectory = homeDirectory
        self.fileExists = fileExists
    }

    /// The saved list, or `nil` while the user never edited it.
    public var customPaths: [String]? {
        defaults.stringArray(forKey: Self.defaultsKey)
    }

    /// True once the user edited the list.
    public var isCustomized: Bool { customPaths != nil }

    /// The paths shown in Settings: the saved list, or the built-in candidates found here.
    public var paths: [String] {
        if let customPaths { return customPaths }
        return Self.builtInRelativePaths
            .map { homeDirectory.appendingPathComponent($0).path }
            .filter(fileExists)
    }

    /// The folders to scan: `paths` that exist, without duplicates or nested repeats.
    public var roots: [URL] {
        var seen = Set<String>()
        return paths.compactMap { path -> URL? in
            let standardized = URL(fileURLWithPath: path).standardizedFileURL
            guard fileExists(standardized.path), seen.insert(standardized.path).inserted else { return nil }
            return standardized
        }
    }

    /// Saves `paths` as the list to scan (trimmed, deduplicated, order kept).
    public func save(_ paths: [String]) {
        var seen = Set<String>()
        let cleaned = paths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            .filter { seen.insert($0).inserted }
        defaults.set(cleaned, forKey: Self.defaultsKey)
    }

    /// Goes back to the built-in candidates.
    public func reset() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
