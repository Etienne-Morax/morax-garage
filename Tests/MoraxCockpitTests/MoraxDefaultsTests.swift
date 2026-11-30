import XCTest
@testable import MoraxCockpitKit

final class MoraxDefaultsTests: XCTestCase {
    func testTheMainAppUsesItsOwnStandardDefaults() {
        XCTAssertTrue(MoraxDefaults.defaults(forBundleID: "com.morax.garage") === UserDefaults.standard)
    }

    func testTheMenuHelperReadsTheMainAppDomain() {
        let defaults = MoraxDefaults.defaults(forBundleID: MoraxDefaults.menuHelperBundleID)

        XCTAssertFalse(defaults === UserDefaults.standard)
    }

    func testOtherProcessesKeepTheirStandardDefaults() {
        XCTAssertTrue(MoraxDefaults.defaults(forBundleID: "com.example.tests") === UserDefaults.standard)
        XCTAssertTrue(MoraxDefaults.defaults(forBundleID: nil) === UserDefaults.standard)
    }

    func testOnlyTheMenuHelperIsKeptAwayFromTheKeychain() {
        XCTAssertFalse(MoraxDefaults.canReadSecrets(bundleID: MoraxDefaults.menuHelperBundleID))
        XCTAssertTrue(MoraxDefaults.canReadSecrets(bundleID: "com.morax.garage"))
        XCTAssertTrue(MoraxDefaults.canReadSecrets(bundleID: nil))
    }
}
