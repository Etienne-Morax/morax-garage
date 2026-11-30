import Foundation
import Observation

/// Reads the Claude subscription limits the status line script saved. Local file
/// reads only; nothing leaves the Mac and no Claude.ai token is involved.
@MainActor
@Observable
public final class ClaudeRateLimitService: TelemetryFeedControlling {
    public static let shared = ClaudeRateLimitService()
    /// The file changes when a Claude Code session refreshes its status line.
    public static let pollingInterval: TimeInterval = 30

    public private(set) var snapshot: ClaudeRateLimitSnapshot?
    public private(set) var isInstalled = false
    public private(set) var isRunning = false

    private let bridge: ClaudeStatusLineBridge
    private let clock: @Sendable () -> Date
    private var pollingTask: Task<Void, Never>?

    public init(bridge: ClaudeStatusLineBridge = ClaudeStatusLineBridge(), now: @escaping @Sendable () -> Date = Date.init) {
        self.bridge = bridge
        self.clock = now
    }

    public func startMonitoring() {
        guard pollingTask == nil else { return }
        isRunning = true
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(Self.pollingInterval))
            }
        }
    }

    public func stopMonitoring() {
        pollingTask?.cancel()
        pollingTask = nil
        isRunning = false
    }

    /// Re-reads whether the bridge is installed and the last saved limits.
    public func refresh() async {
        let bridge = self.bridge
        let now = clock()
        let (installed, snapshot) = await Task.detached { () -> (Bool, ClaudeRateLimitSnapshot?) in
            let installed = bridge.isInstalled
            guard installed,
                  let data = try? Data(contentsOf: bridge.stateURL),
                  let modified = (try? FileManager.default.attributesOfItem(atPath: bridge.stateURL.path))?[.modificationDate] as? Date
            else { return (installed, nil) }
            return (installed, ClaudeRateLimitSnapshot.parse(data, capturedAt: modified, now: now))
        }.value
        isInstalled = installed
        self.snapshot = snapshot
    }

    /// Turns the gauge on: edits `~/.claude/settings.json` (only after the user agreed).
    public func enable() async throws {
        let bridge = self.bridge
        try await Task.detached { try bridge.install() }.value
        await refresh()
    }

    /// Turns the gauge off and restores the previous status line.
    public func disable() async throws {
        let bridge = self.bridge
        try await Task.detached { try bridge.uninstall() }.value
        await refresh()
    }

    public var isClaudeCodePresent: Bool { bridge.isClaudeCodePresent }
}
