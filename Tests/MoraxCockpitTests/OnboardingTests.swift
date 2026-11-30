import XCTest
@testable import MoraxCockpitKit

final class OnboardingTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "com.morax.cockpit.tests.onboarding"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testShowsOnAFreshInstallUntilCompleted() {
        let store = OnboardingStore(defaults: defaults)
        XCTAssertTrue(store.shouldShow)

        store.markCompleted()

        XCTAssertFalse(OnboardingStore(defaults: defaults).shouldShow)
    }

    func testResetShowsItAgain() {
        let store = OnboardingStore(defaults: defaults)
        store.markCompleted()
        store.reset()

        XCTAssertTrue(store.shouldShow)
    }

    func testAnOlderCompletedVersionShowsItAgain() {
        defaults.set(OnboardingStore.currentVersion - 1, forKey: OnboardingStore.completedVersionKey)

        XCTAssertTrue(OnboardingStore(defaults: defaults).shouldShow)
    }

    func testStepsRunInOrderFromWelcomeToAccounts() {
        XCTAssertEqual(OnboardingStep.allCases.first, .welcome)
        XCTAssertEqual(OnboardingStep.welcome.next, .fullDiskAccess)
        XCTAssertEqual(OnboardingStep.fullDiskAccess.next, .menuBar)
        XCTAssertEqual(OnboardingStep.menuBar.next, .accounts)
        XCTAssertNil(OnboardingStep.accounts.next)
        XCTAssertTrue(OnboardingStep.accounts.isLast)
        XCTAssertNil(OnboardingStep.welcome.previous)
    }
}
