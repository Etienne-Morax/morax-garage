import Foundation

/// A folder inside a worktree that only holds rebuildable output.
public struct BuildArtifact: Sendable, Equatable {
    public let url: URL
    /// Path relative to the worktree root, `/`-separated.
    public let relativePath: String
}

/// Finds dependency and build folders in a worktree that are safe to delete for good.
///
/// A folder qualifies only if all of this holds, so a misnamed source folder never does:
/// - its name is in `artifactFolderNames`;
/// - it is a real folder, not a symbolic link;
/// - git ignores it in this worktree (`git check-ignore`);
/// - it holds no tracked file (`git ls-files`, compared without regard to case).
/// Nested repositories are never entered: their own rules are not the worktree's.
/// Leftover tombstones from an interrupted purge (`.morax-purge-*`) are reported as well.
/// Any git failure yields no artifact at all.
public struct BuildArtifactFinder: Sendable {
    public static let artifactFolderNames: Set<String> = [
        "node_modules", ".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".expo",
        ".build", "DerivedData", "build", "dist", "out", "target", ".venv", "venv", ".gradle", "Pods", "coverage",
        ".pnpm-store"
    ]
    /// Artifact folders an `xcodebuild archive` or export may write into.
    static let archiveHoldingNames: Set<String> = ["build", "dist", "out", "target", ".build", "DerivedData"]
    static let releaseArchiveExtensions: Set<String> = ["xcarchive", "ipa"]
    static let archiveSearchDepth = 3
    /// Name prefix of the folder an artifact is renamed to right before it is deleted.
    public static let tombstonePrefix = ".morax-purge-"
    /// How many folder levels below the worktree root are searched (monorepo packages).
    static let maximumDepth = 4
    static let gitTimeout: TimeInterval = 30

    private let gitExecutable: URL

    public init(gitExecutable: URL = URL(fileURLWithPath: "/usr/bin/git")) {
        self.gitExecutable = gitExecutable
    }

    public func findArtifacts(in worktree: URL) async -> [BuildArtifact] {
        let found = Self.collectCandidates(in: worktree)
        guard !found.candidates.isEmpty || !found.tombstones.isEmpty else { return [] }
        guard await isWorkTreeRoot(worktree) else { return [] }

        var accepted = found.tombstones
        if !found.candidates.isEmpty {
            guard let ignored = await ignoredPaths(found.candidates, in: worktree),
                  let tracked = await pathsHoldingTrackedFiles(ignored, in: worktree) else { return [] }
            accepted += ignored.filter { !tracked.contains($0) }
        }
        return accepted.sorted().map { BuildArtifact(url: worktree.appendingPathComponent($0), relativePath: $0) }
    }

    /// True when an `.xcarchive` or `.ipa` sits in `folder`, a few levels deep. An archive
    /// waiting for App Store submission does not rebuild identically: it is left alone.
    public static func holdsReleaseArchive(_ folder: URL) -> Bool {
        guard archiveHoldingNames.contains(folder.lastPathComponent) else { return false }
        var pending: [(url: URL, depth: Int)] = [(folder, 0)]
        while let (current, depth) = pending.popLast() {
            let children = (try? FileManager.default.contentsOfDirectory(at: current, includingPropertiesForKeys: nil)) ?? []
            for child in children {
                if releaseArchiveExtensions.contains(child.pathExtension.lowercased()) { return true }
                if depth + 1 < archiveSearchDepth, FilePaths.isDirectory(child) {
                    pending.append((child, depth + 1))
                }
            }
        }
        return false
    }

    /// Artifact-named folders and tombstones, without descending into either.
    static func collectCandidates(in worktree: URL) -> (candidates: [String], tombstones: [String]) {
        var candidates: [String] = []
        var tombstones: [String] = []
        var pending: [(url: URL, relativePath: String, depth: Int)] = [(worktree, "", 0)]
        while let (folder, relativePath, depth) = pending.popLast() {
            let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for child in children where FilePaths.isDirectory(child) {
                let name = child.lastPathComponent
                let childPath = relativePath.isEmpty ? name : "\(relativePath)/\(name)"
                let isNestedRepository = FileManager.default.fileExists(atPath: child.appendingPathComponent(".git").path)
                if name.hasPrefix(tombstonePrefix) {
                    tombstones.append(childPath)
                } else if isNestedRepository {
                    continue
                } else if artifactFolderNames.contains(name) {
                    candidates.append(childPath)
                } else if !name.hasPrefix("."), depth + 1 < maximumDepth {
                    pending.append((child, childPath, depth + 1))
                }
            }
        }
        return (candidates, tombstones)
    }

    /// Git must see `worktree` itself as the work tree root, never a parent repository.
    private func isWorkTreeRoot(_ worktree: URL) async -> Bool {
        guard let output = await git(["rev-parse", "--show-toplevel"], in: worktree, acceptedExitCodes: [0]) else {
            return false
        }
        let topLevel = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return FilePaths.canonical(URL(fileURLWithPath: topLevel)) == FilePaths.canonical(worktree)
    }

    private func ignoredPaths(_ candidates: [String], in worktree: URL) async -> [String]? {
        // `check-ignore -z` needs stdin, so paths come back one per line. With
        // core.quotePath off only paths holding quotes, backslashes or control characters
        // are quoted: they then match no candidate and are left alone.
        // Exit 1 means "nothing ignored"; anything else but 0 is a failure.
        guard let output = await git(["-c", "core.quotePath=false", "check-ignore", "--"] + candidates, in: worktree, acceptedExitCodes: [0, 1]) else {
            return nil
        }
        let ignored = Set(output.split(separator: "\n").map(String.init))
        return candidates.filter(ignored.contains)
    }

    private func pathsHoldingTrackedFiles(_ candidates: [String], in worktree: URL) async -> Set<String>? {
        guard !candidates.isEmpty else { return [] }
        guard let output = await git(["--literal-pathspecs", "ls-files", "-z", "--"] + candidates, in: worktree, acceptedExitCodes: [0]) else {
            return nil
        }
        // git may spell a tracked path with another case than the folder on disk.
        let trackedFiles = output.split(separator: "\0").map { FilePaths.comparable(String($0)) }
        return Set(candidates.filter { candidate in
            let folder = FilePaths.comparable(candidate)
            return trackedFiles.contains { FilePaths.isSameOrInside($0, folder) }
        })
    }

    private func git(_ arguments: [String], in worktree: URL, acceptedExitCodes: Set<Int32>) async -> String? {
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        let fullArguments = ["-c", "core.fsmonitor=false", "-C", worktree.path] + arguments
        guard let result = try? await PipedCommand.run(
            gitExecutable,
            arguments: fullArguments,
            environment: environment,
            timeout: Self.gitTimeout
        ), acceptedExitCodes.contains(result.status) else {
            return nil
        }
        return result.standardOutput
    }
}
