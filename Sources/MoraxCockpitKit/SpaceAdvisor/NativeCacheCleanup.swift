import Foundation

/// Caches freed by their own tool's command rather than by moving files to the Trash.
public enum NativeCleanupKind: String, Codable, Sendable, CaseIterable, Equatable {
    /// `docker builder prune -f`, then `colima ssh -- sudo fstrim -a` to hand the freed
    /// blocks of the VM disk back to macOS. The VM disk files are never touched.
    case dockerColima
    case pnpm
    case uv
    case npm

    var title: String {
        switch self {
        case .dockerColima: return String(localized: "Docker / Colima : cache de build")
        case .pnpm: return String(localized: "Store pnpm (paquets non référencés)")
        case .uv: return String(localized: "Cache uv (entrées inutilisées)")
        case .npm: return String(localized: "Cache npm")
        }
    }

    public var displayTitle: String { title }

    /// The tool that must be installed.
    var tool: String {
        switch self {
        case .dockerColima: return "docker"
        case .pnpm: return "pnpm"
        case .uv: return "uv"
        case .npm: return "npm"
        }
    }

    /// Program names that mean the manager is running (its cache must not change under it).
    var runningNames: Set<String> {
        switch self {
        case .dockerColima: return []
        case .pnpm: return ["pnpm", "pnpx"]
        case .uv: return ["uv", "uvx"]
        case .npm: return ["npm", "npx", "npm-cli", "npx-cli"]
        }
    }

    /// The command frees at most the size shown: it removes only what nothing references.
    public var sizeIsUpperBound: Bool { self != .npm }

    /// Commands run in order; the first failure stops the rest.
    var commands: [(tool: String, arguments: [String])] {
        switch self {
        case .dockerColima:
            return [("docker", ["builder", "prune", "-f"]), ("colima", ["ssh", "--", "sudo", "fstrim", "-a"])]
        case .pnpm: return [("pnpm", ["store", "prune"])]
        // Never `--force`: it skips uv's own in-use check.
        case .uv: return [("uv", ["cache", "prune"])]
        case .npm: return [("npm", ["cache", "clean", "--force"])]
        }
    }
}

/// Why a native cleanup did not run.
public enum NativeCleanupSkip: String, Sendable, Equatable {
    case notInstalled
    /// The manager runs right now, or the process list is unreadable.
    case managerRunning
    /// Colima is stopped (never started from here) or Docker does not answer.
    case vmStopped
}

/// Finds what the package managers and Docker/Colima can free with their own commands.
public struct NativeCacheScanner: Sendable {
    private let runner: any SpaceCommandRunning

    public init(runner: any SpaceCommandRunning = SystemSpaceCommandRunner()) {
        self.runner = runner
    }

    /// One row per installed tool. A manager running right now gets a blocked row: its
    /// folder must also keep the Trash-based cache rows away while it works.
    public func scan() -> [SpaceSuggestion] {
        let commandLines = runner.runningCommandLines()
        return NativeCleanupKind.allCases.compactMap { kind in
            switch Self.precondition(kind, runner: runner, commandLines: commandLines) {
            case nil: return row(for: kind, isHeld: false)
            case .managerRunning: return row(for: kind, isHeld: true)
            case .notInstalled, .vmStopped: return nil
            }
        }
    }

    /// Why `kind` must not run now, or `nil` when it may.
    static func precondition(
        _ kind: NativeCleanupKind,
        runner: any SpaceCommandRunning,
        commandLines: [String]?
    ) -> NativeCleanupSkip? {
        guard runner.executable(named: kind.tool) != nil else { return .notInstalled }
        if kind == .dockerColima {
            guard let colima = runner.executable(named: "colima") else { return .notInstalled }
            let status = runner.run(colima, arguments: ["status", "--json"], timeout: AIDevSpaceThresholds.probeTimeout)
            return status?.isSuccess == true ? nil : .vmStopped
        }
        guard let commandLines else { return .managerRunning }
        return isRunning(kind, commandLines: commandLines) ? .managerRunning : nil
    }

    /// True when a process runs the manager: its program, or the script node runs, is one
    /// of the manager's names (`node …/npm-cli.js`, `/opt/homebrew/bin/uv run …`).
    static func isRunning(_ kind: NativeCleanupKind, commandLines: [String]) -> Bool {
        commandLines.contains { line in
            line.split(separator: " ").prefix(2).contains { token in
                let name = URL(fileURLWithPath: String(token)).deletingPathExtension().lastPathComponent
                return kind.runningNames.contains(name.lowercased())
            }
        }
    }

    // MARK: - Rows

    private func row(for kind: NativeCleanupKind, isHeld: Bool) -> SpaceSuggestion? {
        switch kind {
        case .dockerColima: return dockerRow()
        case .pnpm: return cacheRow(kind, pathArguments: ["store", "path"], subfolder: nil, isHeld: isHeld)
        case .uv: return cacheRow(kind, pathArguments: ["cache", "dir"], subfolder: nil, isHeld: isHeld)
        case .npm: return cacheRow(kind, pathArguments: ["config", "get", "cache"], subfolder: "_cacache", isHeld: isHeld)
        }
    }

    private func cacheRow(
        _ kind: NativeCleanupKind,
        pathArguments: [String],
        subfolder: String?,
        isHeld: Bool
    ) -> SpaceSuggestion? {
        guard let executable = runner.executable(named: kind.tool),
              let output = runner.run(executable, arguments: pathArguments, timeout: AIDevSpaceThresholds.probeTimeout),
              output.isSuccess else { return nil }
        let path = output.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") else { return nil }
        var folder = URL(fileURLWithPath: path)
        if let subfolder { folder = folder.appendingPathComponent(subfolder) }
        guard FilePaths.isDirectory(folder) else { return nil }
        let footprint = FolderFootprint.measure(folder)
        guard footprint.bytes >= AIDevSpaceThresholds.minimumRowBytes else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: footprint.bytes, countStyle: .file)
        let command = kind.commands.map { ([$0.tool] + $0.arguments).joined(separator: " ") }.joined(separator: String(localized: " puis "))
        return SpaceSuggestion(
            id: "aidev_native_\(kind.rawValue)",
            title: kind.title,
            subtitle: kind.sizeIsUpperBound
                ? "Jusqu'à \(size) (taille du cache) • \(folder.path)"
                : "\(size) • \(folder.path)",
            source: .aiDev,
            sizeBytes: footprint.bytes,
            itemCount: 1,
            riskTier: isHeld ? .blocked : .rebuildCost,
            riskReason: isHeld
                ? String(localized: "Protégé : \(kind.tool) tourne en ce moment (un serveur MCP lancé par \(kind.tool) compte aussi). Relancez l'analyse quand il est arrêté.")
                : String(localized: "Nettoyé par `\(command)`, pas par la Corbeille : l'espace est libéré tout de suite. Les paquets retirés seront re-téléchargés au besoin."),
            urls: [folder],
            actionKind: .nativeCleanup(kind),
            lastModifiedDate: footprint.newestModification
        )
    }

    private func dockerRow() -> SpaceSuggestion? {
        guard let docker = runner.executable(named: "docker"),
              let output = runner.run(docker, arguments: ["system", "df", "--format", "{{json .}}"], timeout: AIDevSpaceThresholds.probeTimeout),
              output.isSuccess,
              let reclaimable = Self.buildCacheReclaimableBytes(output.standardOutput) else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: reclaimable, countStyle: .file)
        return SpaceSuggestion(
            id: "aidev_native_\(NativeCleanupKind.dockerColima.rawValue)",
            title: NativeCleanupKind.dockerColima.title,
            subtitle: String(localized: "Cache de build récupérable : \(size) • fstrim rend ensuite au Mac l'espace libéré dans la VM"),
            source: .aiDev,
            sizeBytes: reclaimable,
            itemCount: 1,
            riskTier: .rebuildCost,
            riskReason: String(localized: "`docker builder prune -f` puis `colima ssh -- sudo fstrim -a` : ni images, ni conteneurs, ni volumes, ni disque de la VM ne sont supprimés. Les prochains builds seront plus longs."),
            urls: [],
            actionKind: .nativeCleanup(.dockerColima)
        )
    }

    /// « Build Cache » reclaimable bytes from `docker system df --format '{{json .}}'`.
    static func buildCacheReclaimableBytes(_ output: String) -> Int64? {
        for line in output.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let row = try? JSONDecoder().decode([String: String].self, from: data),
                  row["Type"] == "Build Cache",
                  let reclaimable = row["Reclaimable"] else { continue }
            return parseDockerSize(reclaimable.split(separator: " ").first.map(String.init) ?? reclaimable)
        }
        return nil
    }

    /// Docker sizes use decimal units: `0B`, `917.5kB`, `3.514GB`.
    static func parseDockerSize(_ text: String) -> Int64? {
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1)]
        for (suffix, factor) in units where text.hasSuffix(suffix) {
            guard let value = Double(text.dropLast(suffix.count)) else { return nil }
            return Int64(value * factor)
        }
        return nil
    }
}

/// Outcome of one native cleanup.
public struct NativeCleanupResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case completed
        case skipped(NativeCleanupSkip)
        case failed(String)
    }

    public let kind: NativeCleanupKind
    public let outcome: Outcome
    /// Free space gained on the volume, measured before and after; `nil` when not run or unreadable.
    public let measuredFreedBytes: Int64?

    /// French summary line.
    public var summary: String {
        switch outcome {
        case .completed:
            guard let freed = measuredFreedBytes else { return String(localized: "\(kind.title) : nettoyé (gain non mesurable).") }
            return String(localized: "\(kind.title) : \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)) libérés (mesuré sur le disque).")
        case .skipped(.notInstalled):
            return String(localized: "\(kind.title) : outil introuvable, rien n'a été lancé.")
        case .skipped(.managerRunning):
            return String(localized: "\(kind.title) : le gestionnaire tourne en ce moment, rien n'a été lancé.")
        case .skipped(.vmStopped):
            return String(localized: "\(kind.title) : Colima est arrêté, rien n'a été lancé (la VM n'est jamais démarrée d'ici).")
        case .failed(let message):
            return String(localized: "\(kind.title) : échec, \(message)")
        }
    }
}

/// Runs a native cleanup after re-checking that it may, and measures the real gain.
public struct NativeCleanupExecutor: Sendable {
    public typealias FreeSpaceReader = @Sendable () -> Int64?

    private let runner: any SpaceCommandRunning
    private let freeSpace: FreeSpaceReader

    public init(
        runner: any SpaceCommandRunning = SystemSpaceCommandRunner(),
        freeSpace: FreeSpaceReader? = nil
    ) {
        self.runner = runner
        self.freeSpace = freeSpace ?? {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            return values?.volumeAvailableCapacity.map(Int64.init)
        }
    }

    public func run(_ kind: NativeCleanupKind) -> NativeCleanupResult {
        let commandLines = kind == .dockerColima ? [] : runner.runningCommandLines()
        if let skip = NativeCacheScanner.precondition(kind, runner: runner, commandLines: commandLines) {
            return NativeCleanupResult(kind: kind, outcome: .skipped(skip), measuredFreedBytes: nil)
        }
        let before = freeSpace()
        for command in kind.commands {
            guard let executable = runner.executable(named: command.tool) else {
                return NativeCleanupResult(kind: kind, outcome: .skipped(.notInstalled), measuredFreedBytes: nil)
            }
            let output = runner.run(executable, arguments: command.arguments, timeout: AIDevSpaceThresholds.nativeCommandTimeout)
            guard let output, output.isSuccess else {
                let detail = output?.standardError.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let commandLine = "\(command.tool) \(command.arguments.joined(separator: " "))"
                let message = detail.isEmpty
                    ? String(localized: "`\(commandLine)` a échoué.")
                    : String(localized: "`\(commandLine)` a échoué : \(String(detail.prefix(200))).")
                return NativeCleanupResult(kind: kind, outcome: .failed(message), measuredFreedBytes: measuredGain(since: before))
            }
        }
        return NativeCleanupResult(kind: kind, outcome: .completed, measuredFreedBytes: measuredGain(since: before))
    }

    private func measuredGain(since before: Int64?) -> Int64? {
        guard let before, let after = freeSpace() else { return nil }
        return max(0, after - before)
    }
}
