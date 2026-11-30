import Foundation
import Testing
@testable import MoraxCockpitKit

struct AppBundleVersionTests {
    @Test("reads the short version and the build from the Info.plist")
    func readsBundleKeys() {
        let version = AppBundleVersion(infoDictionary: [
            "CFBundleShortVersionString": "1.0.5",
            "CFBundleVersion": "202611292030"
        ])
        #expect(version.version == "1.0.5")
        #expect(version.build == "202611292030")
    }

    @Test("falls back to a dash, never to a made-up version, when keys are missing or blank")
    func fallsBackWithoutInventingAVersion() {
        let missing = AppBundleVersion(infoDictionary: nil)
        #expect(missing.version == AppBundleVersion.unknown)
        #expect(missing.build == AppBundleVersion.unknown)

        let blank = AppBundleVersion(infoDictionary: ["CFBundleShortVersionString": "  ", "CFBundleVersion": 42])
        #expect(blank.version == AppBundleVersion.unknown)
        #expect(blank.build == AppBundleVersion.unknown)
    }
}
