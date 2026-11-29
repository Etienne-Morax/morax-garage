import Foundation

/// A fact sent to Morax One: something real happened, never what. No path, size or content.
public struct MoraxOneSignal: Codable, Sendable, Equatable {
    public static let garageApp = "garage"
    public static let maintenanceType = "mac.maintained"

    public let id: String
    public let app: String
    public let type: String
    public let amount: Int
    public let at: String

    public init(id: String, app: String, type: String, amount: Int, at: String) {
        self.id = id
        self.app = app
        self.type = type
        self.amount = amount
        self.at = at
    }

    /// One finished cleanup. The id names that cleanup, so a resend is a duplicate for the
    /// hub, never a second maintenance.
    public static func maintenance(installID: UUID, startedAt: Date, completedAt: Date) -> MoraxOneSignal {
        MoraxOneSignal(
            id: "maint:\(installID.uuidString.lowercased()):\(isoString(startedAt))",
            app: garageApp,
            type: maintenanceType,
            amount: 1,
            at: isoString(completedAt)
        )
    }

    /// Only the facts Garage itself queues: anything else found in the outbox file is not sent.
    var isGarageMaintenance: Bool {
        app == Self.garageApp && type == Self.maintenanceType && amount == 1
            && id.hasPrefix("maint:") && id.count <= Self.maximumIDLength
            && (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(at)) != nil
    }

    /// Matches the hub's `MAX_SIGNAL_ID_LENGTH`.
    static let maximumIDLength = 200

    /// ISO 8601 in UTC with milliseconds, e.g. `2026-10-20T16:30:00.123Z`.
    static func isoString(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// Signals waiting to reach Morax One, oldest first. Value type: every change returns a new outbox.
public struct MoraxOneSignalOutbox: Codable, Sendable, Equatable {
    /// Weeks of cleanups even offline; past it the oldest facts give way to the newest.
    public static let capacity = 500
    /// Matches the hub's `MAX_SIGNALS_PER_BATCH`.
    public static let maximumBatchSize = 50

    public let signals: [MoraxOneSignal]

    public init(signals: [MoraxOneSignal] = []) {
        self.signals = Array(signals.suffix(Self.capacity))
    }

    public var isEmpty: Bool { signals.isEmpty }
    public var count: Int { signals.count }

    /// Adds a signal unless one with the same id is already waiting.
    public func enqueuing(_ signal: MoraxOneSignal) -> MoraxOneSignalOutbox {
        guard !signals.contains(where: { $0.id == signal.id }) else { return self }
        return MoraxOneSignalOutbox(signals: signals + [signal])
    }

    /// The oldest waiting signals, at most `maximumBatchSize` whatever the limit asked.
    public func nextBatch(limit: Int = maximumBatchSize) -> [MoraxOneSignal] {
        let size = min(max(limit, 1), Self.maximumBatchSize)
        return Array(signals.prefix(size))
    }

    public func removing(_ batch: [MoraxOneSignal]) -> MoraxOneSignalOutbox {
        let ids = Set(batch.map(\.id))
        return MoraxOneSignalOutbox(signals: signals.filter { !ids.contains($0.id) })
    }
}

/// The outbox on disk, so waiting signals survive a quit or a restart.
public struct MoraxOneOutboxFile: Sendable {
    public let url: URL

    public init(url: URL = MoraxOneOutboxFile.defaultURL) {
        self.url = url
    }

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return base.appending(path: "MoraxGarage/morax-one-outbox.json")
    }

    /// A missing file is an empty outbox; an unreadable one is logged and treated as empty.
    /// Entries that are not Garage maintenance facts are left out.
    public func load() -> MoraxOneSignalOutbox {
        guard FileManager.default.fileExists(atPath: url.path) else { return MoraxOneSignalOutbox() }
        do {
            let stored = try JSONDecoder().decode(MoraxOneSignalOutbox.self, from: Data(contentsOf: url))
            return MoraxOneSignalOutbox(signals: stored.signals.filter(\.isGarageMaintenance))
        } catch {
            TelemetryLogger.moraxOne.error("Morax One outbox unreadable, starting empty: \(error.localizedDescription, privacy: .public)")
            return MoraxOneSignalOutbox()
        }
    }

    public func save(_ outbox: MoraxOneSignalOutbox) {
        guard !outbox.isEmpty else {
            delete()
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(outbox).write(to: url, options: .atomic)
        } catch {
            TelemetryLogger.moraxOne.error("Morax One outbox write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func delete() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            TelemetryLogger.moraxOne.error("Morax One outbox delete failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
