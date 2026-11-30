import Foundation

/// One Claude subscription window as Claude Code reports it to its status line.
public struct ClaudeRateLimitWindow: Equatable, Sendable {
    /// Share of the window used, 0–100 (it can pass 100 once the limit is hit).
    public let usedPercentage: Double
    public let resetsAt: Date?

    public init(usedPercentage: Double, resetsAt: Date?) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
    }
}

/// The Claude Pro/Max/Ultra limits read from Claude Code's status line input
/// (`rate_limits.five_hour` and `rate_limits.seven_day`). These are the official
/// percentages; the app never reads a Claude.ai session token to get them.
public struct ClaudeRateLimitSnapshot: Equatable, Sendable {
    public let fiveHour: ClaudeRateLimitWindow?
    public let sevenDay: ClaudeRateLimitWindow?
    /// When Claude Code last wrote them (the state file's modification date).
    public let capturedAt: Date

    public init(fiveHour: ClaudeRateLimitWindow?, sevenDay: ClaudeRateLimitWindow?, capturedAt: Date) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.capturedAt = capturedAt
    }

    public var isEmpty: Bool { fiveHour == nil && sevenDay == nil }

    /// Parses the `rate_limits` object saved by the status line script. A window whose
    /// reset time has passed is dropped, as Claude Code itself does.
    public static func parse(_ data: Data, capturedAt: Date, now: Date) -> ClaudeRateLimitSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ClaudeRateLimitSnapshot(
            fiveHour: window(root["five_hour"], now: now),
            sevenDay: window(root["seven_day"], now: now),
            capturedAt: capturedAt
        )
    }

    private static func window(_ value: Any?, now: Date) -> ClaudeRateLimitWindow? {
        guard let object = value as? [String: Any],
              let used = (object["used_percentage"] as? NSNumber)?.doubleValue, used.isFinite else { return nil }
        let resetsAt = (object["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        if let resetsAt, resetsAt <= now { return nil }
        return ClaudeRateLimitWindow(usedPercentage: max(0, used), resetsAt: resetsAt)
    }
}
