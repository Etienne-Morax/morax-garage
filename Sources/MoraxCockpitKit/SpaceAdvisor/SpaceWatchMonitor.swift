import Foundation
import Observation

/// App-lifetime owner of lot 4's background work: the 6-hourly hotspot measurement and the
/// free space check. One background task, a cheap check every `FreeSpaceGuard.checkInterval`;
/// the measurement itself runs only when due and never twice at once.
@Observable
@MainActor
public final class SpaceWatchMonitor {
    public static let shared = SpaceWatchMonitor()
    /// Leaves launch work (window, telemetry) to settle before the first check.
    static let startupDelay: TimeInterval = 60

    public private(set) var lastAlertOutcome: FreeSpaceGuard.Outcome?
    private var task: Task<Void, Never>?

    public init() {}

    public func start(
        tracker: SpaceGrowthTracker = .shared,
        notifier: (any FreeSpaceNotifying)? = nil
    ) {
        guard task == nil else { return }
        let freeSpaceGuard = notifier.map { FreeSpaceGuard(notifier: $0) }
        task = Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.startupDelay * 1_000_000_000))
            while !Task.isCancelled {
                if let freeSpaceGuard {
                    let outcome = await freeSpaceGuard.check()
                    // A rate-limited check says nothing new: keep the last real outcome
                    // (a refused permission stays visible in the panel).
                    if outcome != .rateLimited {
                        await MainActor.run { self?.lastAlertOutcome = outcome }
                    }
                }
                _ = await tracker.measureIfDue()
                try? await Task.sleep(nanoseconds: UInt64(FreeSpaceGuard.checkInterval * 1_000_000_000))
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }
}

extension SpaceWatchMonitor {
    /// Starts the monitor with real notifications when the app runs from its bundle. A click on
    /// the alert brings the main window forward, runs `showDashboard` and asks for the
    /// « Libérer l'espace » sheet, which opens on its Express level. Nothing is deleted.
    public static func startForApp(showDashboard: @escaping @MainActor @Sendable () -> Void) {
        let notifier = UserNotificationFreeSpaceNotifier.makeIfAvailable {
            MainWindowOpener.shared.open()
            showDashboard()
            SpaceSheetRequest.shared.request()
        }
        shared.start(notifier: notifier)
    }
}
