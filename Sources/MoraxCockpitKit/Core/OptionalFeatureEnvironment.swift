import Foundation

/// What is already set up on this Mac, used to pick the first-launch default of the
/// optional features. A provider nobody configured stays off, so a fresh install shows
/// no AI card in error and no Photo Sync tab pointing at volumes that do not exist,
/// while an existing setup keeps every feature it already uses.
public struct OptionalFeatureEnvironment: Sendable, Equatable {
    /// A private usage-quota cockpit URL is configured.
    public var hasUsageCockpitURL: Bool
    /// The Higgsfield CLI (`higgsfield` or `hf`) is installed.
    public var hasHiggsfieldCLI: Bool
    /// The Meta Muse CLI (`muse`) is installed.
    public var hasMuseCLI: Bool
    /// Photo Sync roots were saved once, or set through the environment.
    public var hasPhotoSyncConfiguration: Bool

    public init(
        hasUsageCockpitURL: Bool,
        hasHiggsfieldCLI: Bool,
        hasMuseCLI: Bool,
        hasPhotoSyncConfiguration: Bool
    ) {
        self.hasUsageCockpitURL = hasUsageCockpitURL
        self.hasHiggsfieldCLI = hasHiggsfieldCLI
        self.hasMuseCLI = hasMuseCLI
        self.hasPhotoSyncConfiguration = hasPhotoSyncConfiguration
    }

    /// A Mac with nothing set up: every optional feature defaults to off.
    public static let unconfigured = OptionalFeatureEnvironment(
        hasUsageCockpitURL: false,
        hasHiggsfieldCLI: false,
        hasMuseCLI: false,
        hasPhotoSyncConfiguration: false
    )

    /// Probes this Mac. File-existence checks only: no process is launched.
    public static func detect(
        defaults: UserDefaults,
        usageCockpitBaseURL: String,
        tools: ToolRegistry = .shared,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> OptionalFeatureEnvironment {
        let photoSyncFromEnvironment = environment["MORAX_PHOTOSYNC_SSD_ROOT"] != nil
            || environment["MORAX_PHOTOSYNC_NAS_ROOT"] != nil
        return OptionalFeatureEnvironment(
            hasUsageCockpitURL: !usageCockpitBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            hasHiggsfieldCLI: tools.resolveBinaryPath(name: "higgsfield") != nil
                || tools.resolveBinaryPath(name: "hf") != nil,
            hasMuseCLI: tools.resolveBinaryPath(name: "muse") != nil,
            hasPhotoSyncConfiguration: defaults.data(forKey: PhotoSyncStateService.configurationKey) != nil
                || photoSyncFromEnvironment
        )
    }
}
