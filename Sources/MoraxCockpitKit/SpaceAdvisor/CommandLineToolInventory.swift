import Foundation

/// Names of the command-line tools and background services on this Mac.
///
/// The orphan scan treats an `Application Support` folder without a matching `.app` as
/// a leftover. A tool installed by Homebrew or run by launchd has no `.app`, so without
/// this inventory its live data (Syncthing's identity keys and index, for instance)
/// looks orphaned.
public struct CommandLineToolInventory: Sendable, Equatable {
    /// Normalised names: lowercase letters and digits only.
    public let names: Set<String>

    /// Below this length a name only matches a folder exactly: `node` must not claim `nodeapp`.
    private static let minimumContainedNameLength = 5
    /// Shorter names are too generic to identify a tool.
    private static let minimumNameLength = 3
    /// Reverse-DNS segments and launchd prefixes that never name a tool.
    private static let ignoredSegments: Set<String> = [
        "com", "org", "net", "io", "app", "dev", "mxcl", "homebrew", "agent", "daemon",
        "helper", "launcher", "plist", "apple", "google", "microsoft", "user"
    ]

    public init(names: Set<String>) {
        self.names = Set(names.map(Self.normalize).filter { $0.count >= Self.minimumNameLength })
    }

    /// True when `folderName` belongs to a known tool or service.
    public func owns(folderName: String) -> Bool {
        let folder = Self.normalize(folderName)
        guard folder.count >= Self.minimumNameLength else { return false }
        if names.contains(folder) { return true }
        return names.contains { name in
            name.count >= Self.minimumContainedNameLength && folder.contains(name)
        }
    }

    /// Inventory of this Mac: Homebrew formulae and casks, launchd jobs, running executables.
    public static func current(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> CommandLineToolInventory {
        let packageDirectories = [
            "/opt/homebrew/Cellar", "/opt/homebrew/Caskroom",
            "/usr/local/Cellar", "/usr/local/Caskroom"
        ].map { URL(fileURLWithPath: $0) }
        let launchAgentDirectories = [
            homeDirectory.appendingPathComponent("Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchDaemons")
        ]
        let executables = ProcessWorkingDirectoryProbe.readProcessPaths()?.executables ?? []
        return scan(
            packageDirectories: packageDirectories,
            launchAgentDirectories: launchAgentDirectories,
            executablePaths: executables
        )
    }

    /// Builds an inventory from explicit sources (tests use temporary directories).
    public static func scan(
        packageDirectories: [URL],
        launchAgentDirectories: [URL],
        executablePaths: Set<String>
    ) -> CommandLineToolInventory {
        var names = Set<String>()
        for directory in packageDirectories {
            names.formUnion(entryNames(in: directory))
        }
        for directory in launchAgentDirectories {
            for entry in entryNames(in: directory) where entry.hasSuffix(".plist") {
                let label = String(entry.dropLast(".plist".count))
                names.formUnion(meaningfulSegments(of: label))
            }
        }
        for path in executablePaths {
            names.insert(URL(fileURLWithPath: path).lastPathComponent)
        }
        return CommandLineToolInventory(names: names)
    }

    private static func entryNames(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    private static func meaningfulSegments(of label: String) -> [String] {
        label.split(separator: ".")
            .map { normalize(String($0)) }
            .filter { $0.count >= minimumNameLength && !ignoredSegments.contains($0) }
    }

    static func normalize(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }
}
