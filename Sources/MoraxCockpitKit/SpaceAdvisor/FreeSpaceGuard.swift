import Foundation
import Observation
@preconcurrency import UserNotifications

/// Posts the low free space alert. Injected so tests never post a real notification.
public protocol FreeSpaceNotifying: Sendable {
    /// Asks once (the system remembers the answer). False when denied or unavailable.
    func isAuthorized() async -> Bool
    /// True when the notification was handed to the system.
    func postLowSpaceAlert(title: String, body: String) async -> Bool
}

/// When the last alert was attempted, kept across launches.
public protocol FreeSpaceAlertLog: Sendable {
    func lastAttempt() -> Date?
    func recordAttempt(_ date: Date)
}

public struct UserDefaultsFreeSpaceAlertLog: FreeSpaceAlertLog {
    static let lastAttemptKey = "morax_free_space_alert_last_attempt"

    public init() {}

    public func lastAttempt() -> Date? {
        UserDefaults.standard.object(forKey: Self.lastAttemptKey) as? Date
    }

    public func recordAttempt(_ date: Date) {
        UserDefaults.standard.set(date, forKey: Self.lastAttemptKey)
    }
}

/// Warns when free space drops below the existing `diskBufferTargetGB` setting. No new
/// threshold: which value should alert is an open decision (v2 design doc, §6.4).
public actor FreeSpaceGuard {
    /// How often the monitor checks free space. Cheap: one volume query.
    public static let checkInterval: TimeInterval = 15 * 60
    /// At most one alert attempt per period, whatever the number of checks.
    public static let alertRepeatInterval: TimeInterval = 24 * 3600
    static let bytesPerGB: Double = 1024 * 1024 * 1024

    public enum Outcome: Sendable, Equatable {
        case unknownFreeSpace
        case aboveThreshold
        case rateLimited
        case permissionDenied
        case postFailed
        case notified
    }

    private let notifier: any FreeSpaceNotifying
    private let freeBytes: @Sendable () -> Int64?
    private let thresholdGB: @Sendable () -> Double
    private let log: any FreeSpaceAlertLog
    private let clock: @Sendable () -> Date

    public init(
        notifier: any FreeSpaceNotifying,
        freeBytes: @escaping @Sendable () -> Int64? = FreeSpaceGuard.systemFreeBytes,
        thresholdGB: @escaping @Sendable () -> Double = FreeSpaceGuard.configuredThresholdGB,
        log: any FreeSpaceAlertLog = UserDefaultsFreeSpaceAlertLog(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.notifier = notifier
        self.freeBytes = freeBytes
        self.thresholdGB = thresholdGB
        self.log = log
        self.clock = clock
    }

    public func check() async -> Outcome {
        guard let free = freeBytes() else { return .unknownFreeSpace }
        let threshold = thresholdGB()
        let freeGB = Double(free) / Self.bytesPerGB
        guard freeGB < threshold else { return .aboveThreshold }

        let now = clock()
        if let last = log.lastAttempt(), now.timeIntervalSince(last) < Self.alertRepeatInterval {
            return .rateLimited
        }
        // Recorded before asking: a refusal must not bring the question back at every check.
        log.recordAttempt(now)

        guard await notifier.isAuthorized() else {
            TelemetryLogger.lifecycle.info("Low free space alert not shown: notifications not allowed")
            return .permissionDenied
        }
        let posted = await notifier.postLowSpaceAlert(
            title: String(localized: "Espace disque bas"),
            body: Self.alertBody(freeGB: freeGB, thresholdGB: threshold)
        )
        return posted ? .notified : .postFailed
    }

    static func alertBody(freeGB: Double, thresholdGB: Double) -> String {
        String(format: String(localized: "%.0f Go libres, sous la réserve de %.0f Go. Cliquer pour ouvrir « Libérer l'espace »."), freeGB, thresholdGB)
    }

    /// Same measure as the dashboard and menu bar gauge, so the alert and the gauge agree.
    public static let systemFreeBytes: @Sendable () -> Int64? = {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    public static let configuredThresholdGB: @Sendable () -> Double = {
        let key = AppSettings.diskBufferTargetGBKey
        guard MoraxDefaults.shared.object(forKey: key) != nil else { return AppSettings.defaultDiskBufferTargetGB }
        return AppSettings.clampedDiskBufferTargetGB(MoraxDefaults.shared.double(forKey: key))
    }
}

/// Asks the main window to show the « Libérer l'espace » sheet. A flag, not a one-shot event:
/// the dashboard may not be on screen when the notification is clicked.
@Observable
@MainActor
public final class SpaceSheetRequest {
    public static let shared = SpaceSheetRequest()
    public private(set) var isPending = false

    public init() {}

    public func request() { isPending = true }

    /// True once per request.
    public func consume() -> Bool {
        guard isPending else { return false }
        isPending = false
        return true
    }
}

/// Real notifications. Created only inside an app bundle and never under tests:
/// `UNUserNotificationCenter.current()` traps in a process without a bundle.
public final class UserNotificationFreeSpaceNotifier: NSObject, FreeSpaceNotifying, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let categoryIdentifier = "morax.lowFreeSpace"
    static let requestIdentifier = "morax.lowFreeSpace.alert"

    private let onOpen: @MainActor @Sendable () -> Void

    private init(onOpen: @escaping @MainActor @Sendable () -> Void) {
        self.onOpen = onOpen
    }

    /// Nil outside an app bundle or under tests.
    @MainActor
    public static func makeIfAvailable(onOpen: @escaping @MainActor @Sendable () -> Void) -> UserNotificationFreeSpaceNotifier? {
        guard !TestEnvironmentGuard.isRunningTests, Bundle.main.bundleIdentifier != nil,
              Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let notifier = UserNotificationFreeSpaceNotifier(onOpen: onOpen)
        UNUserNotificationCenter.current().delegate = notifier
        return notifier
    }

    public func isAuthorized() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            return false
        }
    }

    public func postLowSpaceAlert(title: String, body: String) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.categoryIdentifier
        let request = UNNotificationRequest(identifier: Self.requestIdentifier, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            TelemetryLogger.lifecycle.error("Low free space alert not posted: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.content.categoryIdentifier == Self.categoryIdentifier {
            let onOpen = self.onOpen
            Task { @MainActor in onOpen() }
        }
        completionHandler()
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
