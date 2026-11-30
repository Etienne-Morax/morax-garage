import Foundation

/// Version and build of the running app, read from its Info.plist. Settings shows this
/// directly: it must not depend on which updater (Sparkle or the GitHub check) is active.
public struct AppBundleVersion: Equatable, Sendable {
    /// Shown when the bundle has no such key (a test runner, a bare executable).
    static let unknown = "—"

    public let version: String
    public let build: String

    public init(infoDictionary: [String: Any]?) {
        version = Self.value(infoDictionary?["CFBundleShortVersionString"])
        build = Self.value(infoDictionary?["CFBundleVersion"])
    }

    public static var current: AppBundleVersion {
        AppBundleVersion(infoDictionary: Bundle.main.infoDictionary)
    }

    private static func value(_ raw: Any?) -> String {
        guard let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return unknown }
        return text
    }
}
