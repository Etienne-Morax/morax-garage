import Foundation

/// A folder whose size the « Pourquoi l'espace revient » panel follows over time.
public struct SpaceHotspot: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let title: String
    /// Folder to size; nil for the swap, read from `vm.swapusage` instead.
    public let path: String?

    public init(id: String, title: String, path: String?) {
        self.id = id
        self.title = title
        self.path = path
    }

    public static let swapId = "swap"

    /// The fixed-path hotspots of the v2 diagnosis. node_modules, `.build` and worktrees are
    /// spread across the projects and cannot be sized without a full scan: they are not here.
    public static func defaults(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        uid: uid_t = getuid()
    ) -> [SpaceHotspot] {
        func inHome(_ relative: String) -> String { home.appendingPathComponent(relative).path }
        return [
            SpaceHotspot(id: "claude-scratchpads", title: String(localized: "Scratchpads Claude (/private/tmp)"), path: "/private/tmp/claude-\(uid)"),
            SpaceHotspot(id: "codex", title: "~/.codex", path: inHome(".codex")),
            SpaceHotspot(id: "superpowers", title: String(localized: "Archive des conversations (~/.config/superpowers)"), path: inHome(".config/superpowers")),
            SpaceHotspot(id: "claude-vm-bundles", title: "VM Claude (vm_bundles)", path: inHome("Library/Application Support/Claude/vm_bundles")),
            SpaceHotspot(id: "colima", title: String(localized: "Disques Colima (~/.colima)"), path: inHome(".colima")),
            SpaceHotspot(id: "pnpm", title: "Store pnpm", path: inHome("Library/pnpm")),
            SpaceHotspot(id: "claude-home", title: "~/.claude", path: inHome(".claude")),
            SpaceHotspot(id: "dot-cache", title: "~/.cache (Hugging Face, uv…)", path: inHome(".cache")),
            SpaceHotspot(id: "library-caches", title: "~/Library/Caches", path: inHome("Library/Caches")),
            SpaceHotspot(id: "trash", title: String(localized: "Corbeille"), path: inHome(".Trash")),
            SpaceHotspot(id: swapId, title: "Swap", path: nil)
        ]
    }
}

public struct SpaceGrowthSample: Sendable, Equatable, Codable {
    public let date: Date
    /// Bytes per hotspot id. A hotspot missing from the map was absent or unreadable.
    public let sizes: [String: Int64]

    public init(date: Date, sizes: [String: Int64]) {
        self.date = date
        self.sizes = sizes
    }
}

public struct SpaceGrowthRate: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable {
        /// Never measured, or absent at the last measurement.
        case missing
        /// Not enough history yet for a rate (a single point, or points too close together).
        case firstMeasurement
        case rate(bytesPerDay: Double, since: Date)
    }

    public var id: String { hotspot.id }
    public let hotspot: SpaceHotspot
    public let latestBytes: Int64?
    public let status: Status
}

/// Sizes the hotspots: allocated bytes, so sparse VM disks count for what they really hold.
public protocol SpaceSizeMeasuring: Sendable {
    /// Nil when the folder does not exist.
    func allocatedSize(atPath path: String) async -> Int64?
    func swapUsedBytes() async -> Int64?
}

public protocol SpaceGrowthStoring: Sendable {
    func load() -> [SpaceGrowthSample]
    func save(_ samples: [SpaceGrowthSample])
}

/// Measures the hotspots every `measurementInterval`, keeps a small time series and turns it
/// into GB/day since the last cleanup. One measurement at a time; a call while one runs is skipped.
public actor SpaceGrowthTracker {
    public static let measurementInterval: TimeInterval = 6 * 3600
    /// A rate needs at least this much history behind it.
    static let minimumRateSpan: TimeInterval = 3 * 3600
    /// A drop of at least this much marks a cleanup: growth is counted from there.
    static let cleanupDropBytes: Int64 = 256 * 1024 * 1024
    static let retention: TimeInterval = 30 * 86400
    static let maximumSamples = 200

    public enum Outcome: Sendable, Equatable {
        case measured
        case notDue
        case skippedAlreadyRunning
    }

    public static let shared = SpaceGrowthTracker(
        hotspots: SpaceHotspot.defaults(),
        measurer: FileSystemSpaceSizeMeasurer(),
        store: FileSpaceGrowthStore()
    )

    private let hotspots: [SpaceHotspot]
    private let measurer: any SpaceSizeMeasuring
    private let store: any SpaceGrowthStoring
    private let clock: @Sendable () -> Date
    private var samples: [SpaceGrowthSample]?
    private var isMeasuring = false

    public init(
        hotspots: [SpaceHotspot],
        measurer: any SpaceSizeMeasuring,
        store: any SpaceGrowthStoring,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.hotspots = hotspots
        self.measurer = measurer
        self.store = store
        self.clock = clock
    }

    /// Due when the last persisted sample is older than the interval, so a relaunch never re-measures.
    public func measureIfDue() async -> Outcome {
        guard !isMeasuring else { return .skippedAlreadyRunning }
        let now = clock()
        if let last = loadedSamples().last?.date, now.timeIntervalSince(last) < Self.measurementInterval {
            return .notDue
        }
        isMeasuring = true
        defer { isMeasuring = false }

        var sizes: [String: Int64] = [:]
        for hotspot in hotspots {
            let size: Int64?
            if let path = hotspot.path {
                size = await measurer.allocatedSize(atPath: path)
            } else {
                size = await measurer.swapUsedBytes()
            }
            if let size { sizes[hotspot.id] = size }
        }
        let updated = Self.pruned(loadedSamples() + [SpaceGrowthSample(date: now, sizes: sizes)], now: now)
        samples = updated
        store.save(updated)
        return .measured
    }

    public func rates() -> [SpaceGrowthRate] {
        Self.rates(for: hotspots, samples: loadedSamples())
    }

    public func lastMeasurementDate() -> Date? {
        loadedSamples().last?.date
    }

    private func loadedSamples() -> [SpaceGrowthSample] {
        if let samples { return samples }
        let loaded = store.load().sorted { $0.date < $1.date }
        samples = loaded
        return loaded
    }

    static func pruned(_ samples: [SpaceGrowthSample], now: Date) -> [SpaceGrowthSample] {
        let recent = samples.filter { now.timeIntervalSince($0.date) <= retention }
        return Array(recent.suffix(maximumSamples))
    }

    // MARK: - Rates

    static func rates(for hotspots: [SpaceHotspot], samples: [SpaceGrowthSample]) -> [SpaceGrowthRate] {
        let ordered = samples.sorted { $0.date < $1.date }
        return hotspots.map { hotspot in
            let points = ordered.compactMap { sample in sample.sizes[hotspot.id].map { (date: sample.date, bytes: $0) } }
            let latestIsPresent = ordered.last?.sizes[hotspot.id] != nil
            guard latestIsPresent, let latest = points.last else {
                return SpaceGrowthRate(hotspot: hotspot, latestBytes: nil, status: .missing)
            }
            return SpaceGrowthRate(hotspot: hotspot, latestBytes: latest.bytes, status: status(for: points))
        }
    }

    /// Growth from the last cleanup (a drop of at least `cleanupDropBytes`) to the latest point,
    /// over the real time between them: gaps in the series stretch the span, they do not inflate the rate.
    static func status(for points: [(date: Date, bytes: Int64)]) -> SpaceGrowthRate.Status {
        guard points.count >= 2 else { return .firstMeasurement }
        var baseIndex = 0
        for index in points.indices.dropFirst() where points[index - 1].bytes - points[index].bytes >= cleanupDropBytes {
            baseIndex = index
        }
        let base = points[baseIndex]
        let latest = points[points.count - 1]
        let span = latest.date.timeIntervalSince(base.date)
        guard span >= minimumRateSpan else { return .firstMeasurement }
        let perDay = Double(latest.bytes - base.bytes) / span * 86400
        return .rate(bytesPerDay: perDay, since: base.date)
    }
}

// MARK: - Production measurer and store

public struct FileSystemSpaceSizeMeasurer: SpaceSizeMeasuring {
    static let walkBatchSize = 2000

    public init() {}

    public func allocatedSize(atPath path: String) async -> Int64? {
        await Task.detached(priority: .background) { Self.walk(path) }.value
    }

    public func swapUsedBytes() async -> Int64? {
        SystemMemoryCalculator.sampleCurrent().swapUsedBytes
    }

    /// Sum of allocated file sizes below `path`, without following links.
    static func walk(_ path: String) -> Int64? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: isDirectory.boolValue)
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard isDirectory.boolValue else {
            return Int64((try? root.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in true }
        ) else { return nil }
        var total: Int64 = 0
        var isDone = false
        // Drained in batches: one pool for a million entries would hold them all until the end.
        while !isDone {
            autoreleasepool {
                for _ in 0..<walkBatchSize {
                    guard let url = enumerator.nextObject() as? URL else {
                        isDone = true
                        return
                    }
                    guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
                    total += Int64(values.totalFileAllocatedSize ?? 0)
                }
            }
        }
        return total
    }
}

/// `space-growth.json` in Application Support/MoraxGarage. An unreadable file starts a new series.
public struct FileSpaceGrowthStore: SpaceGrowthStoring {
    private let fileURL: URL

    public init(fileURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MoraxGarage/space-growth.json")) {
        self.fileURL = fileURL
    }

    public func load() -> [SpaceGrowthSample] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        do {
            return try JSONDecoder().decode([SpaceGrowthSample].self, from: data)
        } catch {
            TelemetryLogger.lifecycle.warning("space-growth.json unreadable, starting a new series: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    public func save(_ samples: [SpaceGrowthSample]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(samples).write(to: fileURL, options: .atomic)
        } catch {
            TelemetryLogger.lifecycle.error("space-growth.json not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}
