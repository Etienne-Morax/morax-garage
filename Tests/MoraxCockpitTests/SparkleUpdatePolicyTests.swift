import Foundation
import Testing
@testable import MoraxCockpitKit

struct SparkleUpdatePolicyTests {
    /// 32 arbitrary bytes, base64 encoded: the shape of an Ed25519 public key.
    private static let wellFormedKey = Data((0..<32).map { UInt8($0) }).base64EncodedString()

    @Test("accepts a base64 Ed25519 public key, surrounding whitespace included")
    func acceptsWellFormedKey() {
        #expect(SparkleUpdatePolicy.isUsablePublicKey(Self.wellFormedKey))
        #expect(SparkleUpdatePolicy.isUsablePublicKey("  \(Self.wellFormedKey)\n"))
    }

    @Test("rejects the placeholder, empty, missing and wrong-length keys",
          arguments: [nil, "", "   ", "REPLACE_WITH_SPARKLE_PUBLIC_ED_KEY",
                      Data(repeating: 1, count: 31).base64EncodedString(),
                      Data(repeating: 1, count: 64).base64EncodedString()])
    func rejectsUnusableKeys(_ value: String?) {
        #expect(!SparkleUpdatePolicy.isUsablePublicKey(value))
    }

    @Test("disabled turns scheduled checks off")
    func disabledTurnsChecksOff() {
        #expect(!SparkleUpdatePolicy.schedule(for: .disabled).automaticallyChecks)
    }

    @Test("every other frequency checks automatically, never faster than Sparkle allows",
          arguments: [UpdateCheckFrequency.silent, .onLaunch, .daily, .weekly])
    func enabledFrequenciesCheck(_ frequency: UpdateCheckFrequency) {
        let schedule = SparkleUpdatePolicy.schedule(for: frequency)
        #expect(schedule.automaticallyChecks)
        #expect(schedule.checkInterval >= SparkleUpdatePolicy.minimumCheckInterval)
    }

    @Test("intervals follow the setting")
    func intervalsFollowSetting() {
        #expect(SparkleUpdatePolicy.schedule(for: .onLaunch).checkInterval == 3_600)
        #expect(SparkleUpdatePolicy.schedule(for: .daily).checkInterval == 86_400)
        #expect(SparkleUpdatePolicy.schedule(for: .silent).checkInterval == 86_400)
        #expect(SparkleUpdatePolicy.schedule(for: .weekly).checkInterval == 604_800)
    }

    @Test("the feed is the appcast of the latest public release")
    func feedURL() {
        #expect(SparkleUpdatePolicy.feedURL.absoluteString
            == "https://github.com/Etienne-Morax/morax-garage/releases/latest/download/appcast.xml")
    }
}
