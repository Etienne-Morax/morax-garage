import XCTest
@testable import MoraxCockpitKit

/// A fresh install must not show AI cards or the Photo Sync tab for services the user
/// never set up, while an existing setup keeps every feature it already uses.
final class OptionalFeatureDefaultsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "com.morax.cockpit.tests.optional-features"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    @MainActor
    func testEveryOptionalFeatureIsOffOnAnUnconfiguredMac() {
        let settings = AppSettings(defaults: defaults, featureEnvironment: .unconfigured)

        XCTAssertFalse(settings.usageQuotasEnabled)
        XCTAssertFalse(settings.higgsfieldMonitoringEnabled)
        XCTAssertFalse(settings.metamuseMonitoringEnabled)
        XCTAssertFalse(settings.photoSyncEnabled)
    }

    @MainActor
    func testFeaturesAlreadySetUpDefaultToOn() {
        let configured = OptionalFeatureEnvironment(
            hasUsageCockpitURL: true,
            hasHiggsfieldCLI: true,
            hasMuseCLI: true,
            hasPhotoSyncConfiguration: true
        )
        let settings = AppSettings(defaults: defaults, featureEnvironment: configured)

        XCTAssertTrue(settings.usageQuotasEnabled)
        XCTAssertTrue(settings.higgsfieldMonitoringEnabled)
        XCTAssertTrue(settings.metamuseMonitoringEnabled)
        XCTAssertTrue(settings.photoSyncEnabled)
    }

    @MainActor
    func testFirstLaunchDefaultIsSavedForViewsReadingTheKeysDirectly() {
        _ = AppSettings(defaults: defaults, featureEnvironment: .unconfigured)

        XCTAssertEqual(defaults.object(forKey: AppSettings.usageQuotasEnabledKey) as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: AppSettings.higgsfieldMonitoringEnabledKey) as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: AppSettings.metamuseMonitoringEnabledKey) as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: AppSettings.photoSyncEnabledKey) as? Bool, false)
    }

    @MainActor
    func testAStoredChoiceWinsOverTheDetectedEnvironment() {
        defaults.set(true, forKey: AppSettings.higgsfieldMonitoringEnabledKey)
        defaults.set(false, forKey: AppSettings.photoSyncEnabledKey)
        let configured = OptionalFeatureEnvironment(
            hasUsageCockpitURL: false,
            hasHiggsfieldCLI: false,
            hasMuseCLI: false,
            hasPhotoSyncConfiguration: true
        )

        let settings = AppSettings(defaults: defaults, featureEnvironment: configured)

        XCTAssertTrue(settings.higgsfieldMonitoringEnabled)
        XCTAssertFalse(settings.photoSyncEnabled)
    }

    @MainActor
    func testToggledValuePersists() {
        let settings = AppSettings(defaults: defaults, featureEnvironment: .unconfigured)
        settings.photoSyncEnabled = true

        let reloaded = AppSettings(defaults: defaults, featureEnvironment: .unconfigured)
        XCTAssertTrue(reloaded.photoSyncEnabled)
    }

    func testDetectReportsAConfiguredCockpitURLAndSavedPhotoSyncRoots() {
        defaults.set(Data("{}".utf8), forKey: PhotoSyncStateService.configurationKey)

        let detected = OptionalFeatureEnvironment.detect(
            defaults: defaults,
            usageCockpitBaseURL: " https://cockpit.example ",
            environment: [:]
        )

        XCTAssertTrue(detected.hasUsageCockpitURL)
        XCTAssertTrue(detected.hasPhotoSyncConfiguration)
    }

    func testDetectReportsNothingSetUpForABlankURLAndNoSavedRoots() {
        let detected = OptionalFeatureEnvironment.detect(
            defaults: defaults,
            usageCockpitBaseURL: "   ",
            environment: [:]
        )

        XCTAssertFalse(detected.hasUsageCockpitURL)
        XCTAssertFalse(detected.hasPhotoSyncConfiguration)
    }

    func testDetectHonoursPhotoSyncRootsFromTheEnvironment() {
        let detected = OptionalFeatureEnvironment.detect(
            defaults: defaults,
            usageCockpitBaseURL: "",
            environment: ["MORAX_PHOTOSYNC_NAS_ROOT": "/Volumes/Archive"]
        )

        XCTAssertTrue(detected.hasPhotoSyncConfiguration)
    }
}
