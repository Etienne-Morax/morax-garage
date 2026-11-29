import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("Usage quota footer label")
struct UsageQuotaFooterLabelTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("stale gauge with a fresh snapshot shows the gauge age, not snapshot age")
    func staleGaugeShowsGaugeAge() {
        // Reproduces the reported Claude Max case: the server snapshot is fresh
        // ("à l'instant") but the provider reading is 3 days old.
        let observedAt = now.addingTimeInterval(-3 * 86_400)
        let gauge = makeGauge(observedAt: observedAt, stale: true, observedLabel: "relevé il y a 3 j")
        let snapshot = UsageQuotaSnapshot(ok: true, capturedAt: now, gauges: [gauge], paidApiMonthToDate: [])
        #expect(gauge.footerBaseLabel(snapshot: snapshot, offline: false, at: now) == "relevé il y a 3 j")
    }

    @Test("fresh gauge shows its own label")
    func freshGaugeShowsOwnLabel() {
        let gauge = makeGauge(observedAt: now, stale: false, observedLabel: "relevé récent")
        let snapshot = UsageQuotaSnapshot(ok: true, capturedAt: now, gauges: [gauge], paidApiMonthToDate: [])
        #expect(gauge.footerBaseLabel(snapshot: snapshot, offline: false, at: now) == "relevé récent")
    }

    @Test("offline cache with a fresh-looking gauge shows the cache age")
    func offlineCacheShowsSnapshotAge() {
        let capturedAt = now.addingTimeInterval(-3 * 3_600)
        let gauge = makeGauge(observedAt: capturedAt, stale: false, observedLabel: "relevé récent")
        let snapshot = UsageQuotaSnapshot(ok: true, capturedAt: capturedAt, gauges: [gauge], paidApiMonthToDate: [])
        #expect(gauge.footerBaseLabel(snapshot: snapshot, offline: true, at: now) == snapshot.localObservedLabel(at: now))
    }

    @Test("empty gauge label falls back to the snapshot label")
    func emptyGaugeLabelFallsBack() {
        let gauge = makeGauge(observedAt: now.addingTimeInterval(-3 * 86_400), stale: true, observedLabel: "")
        let snapshot = UsageQuotaSnapshot(ok: true, capturedAt: now, gauges: [gauge], paidApiMonthToDate: [])
        #expect(gauge.footerBaseLabel(snapshot: snapshot, offline: false, at: now) == snapshot.localObservedLabel(at: now))
    }

    private func makeGauge(observedAt: Date, stale: Bool, observedLabel: String) -> ProviderQuotaGauge {
        let window = QuotaWindow(windowMinutes: 300, label: "5 heures", usedPercent: 2, remainingPercent: 98,
                                 resetsAt: now.addingTimeInterval(3_600), observedAt: observedAt, tone: .ok,
                                 resetLabel: "reset dans 1 h", resetAtLabel: "3 nov., 15:00")
        return ProviderQuotaGauge(provider: "claude", label: "Claude Max", planType: "Max",
                                  windows: [window], worst: window, outer: window, inner: nil,
                                  tone: .ok, observedAt: observedAt, stale: stale, observedLabel: observedLabel)
    }
}
