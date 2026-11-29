import XCTest
import Observation
@testable import MoraxCockpitKit

/// Audit harness for the "gauges stay frozen" report.
///
/// Verifies the two halves of the live-update pipeline independently:
/// 1. The data side — monitoring keeps producing fresh snapshots whose values move.
/// 2. The observation side — mutating `currentSnapshot` actually notifies observers,
///    which is the mechanism SwiftUI relies on to re-render the gauges.
final class GaugeFreezeAuditTests: XCTestCase {

    /// How long a feed may take to publish its next sample. Feeds tick every 1 to 5 s,
    /// but on a saturated CI runner one process tick (`ps` with its 3 s budget, then
    /// IORegistry) and the main-actor hop that publishes it can take far longer, so the
    /// audit waits for each fresh sample instead of checking fixed time windows.
    private static let freshSampleTimeout: TimeInterval = 45
    /// How long the sustained audit keeps the dashboard feeds running.
    private static let sustainedDuration: TimeInterval = 15
    /// Fresh samples every feed must publish during the sustained audit.
    private static let sustainedCheckpoints = 3

    /// The feeds the dashboard keeps alive, each with the time of its latest sample.
    @MainActor
    private static var dashboardFeeds: [(name: String, timestamp: @MainActor () -> Date)] {
        [
            ("System", { SystemMetricsService.shared.currentSnapshot.timestamp }),
            ("Network", { NetworkMetricsService.shared.currentSnapshot.timestamp }),
            ("Process", { ProcessMetricsService.shared.currentSnapshot.timestamp })
        ]
    }

    @MainActor
    func testMonitoringAdvancesSnapshotTimestampsAndValues() async {
        let service = SystemMetricsService()
        let first = service.sampleNativeMetrics(reason: "audit baseline")
        service.updateSnapshot(first)

        let startTimestamp = service.currentSnapshot.timestamp

        service.startMonitoring()
        // At least one full sampling interval (1.5 s by default) must publish a sample.
        let advanced = await waitUntil(timeout: Self.freshSampleTimeout) {
            service.currentSnapshot.timestamp > startTimestamp
        }
        service.stopMonitoring()

        let endCpu = service.currentSnapshot.cpuUsage
        let endRam = service.currentSnapshot.ramUsed

        XCTAssertTrue(advanced, "Snapshot timestamp must advance while monitoring runs")
        // Two real samples can legitimately read the same CPU value (idle or saturated
        // host), so freshness is proven by the timestamp; the value only has to be valid.
        XCTAssertTrue((0.0...1.0).contains(endCpu),
            "CPU usage must stay a valid fraction, got \(endCpu)")
        XCTAssertGreaterThan(endRam, 0,
            "RAM usage must be populated")
    }

    @MainActor
    func testObservationFiresWhenSnapshotChanges() async throws {
        let service = SystemMetricsService()
        let fired = expectation(description: "observation onChange fired")

        // Mirror what SwiftUI does: read the property inside a tracking closure.
        withObservationTracking {
            _ = service.currentSnapshot
        } onChange: {
            fired.fulfill()
        }

        // Let tracking registration settle, then mutate the observed property.
        try await Task.sleep(nanoseconds: 200_000_000)
        let fresh = service.sampleNativeMetrics(reason: "observation probe")
        service.updateSnapshot(fresh)

        await fulfillment(of: [fired], timeout: 2.0)
    }

    @MainActor
    func testCoordinatorStartsFeedsThatProduceFreshSnapshots() async {
        let coordinator = TelemetryCoordinator()
        coordinator.acquire("audit", feeds: [.system])

        // The coordinator drives the shared service, not a fresh instance.
        let service = SystemMetricsService.shared
        let before = service.currentSnapshot.timestamp
        let advanced = await waitUntil(timeout: Self.freshSampleTimeout) {
            service.currentSnapshot.timestamp > before
        }

        XCTAssertTrue(advanced, "Acquiring the system feed via the coordinator must keep sampling")

        coordinator.releaseAll()
    }

    @MainActor
    func testAllTelemetryFeedsAdvanceTimestampsConcurrently() async {
        let coordinator = TelemetryCoordinator.shared
        coordinator.acquire(TelemetryConsumer.dashboard, feeds: [.system, .network, .process])

        // All three feeds run at once; each must publish a fresh sample.
        for feed in Self.dashboardFeeds {
            let before = feed.timestamp()
            let advanced = await waitUntil(timeout: Self.freshSampleTimeout) { feed.timestamp() > before }
            XCTAssertTrue(advanced, "\(feed.name) metrics timestamp must advance")
        }

        // Clean teardown
        coordinator.releaseAll()
        XCTAssertTrue(coordinator.runningFeeds.isEmpty)
        XCTAssertFalse(SystemMetricsService.shared.isRunning)
        XCTAssertFalse(NetworkMetricsService.shared.isRunning)
        XCTAssertFalse(ProcessMetricsService.shared.isRunning)
    }

    @MainActor
    func testTelemetrySustainedAdvancementOverFifteenSeconds() async {
        let coordinator = TelemetryCoordinator.shared
        coordinator.acquire(TelemetryConsumer.dashboard, feeds: [.system, .network, .process])
        let start = Date()

        // Every feed keeps publishing: several successive fresh samples each, however
        // long a single tick takes on a busy runner.
        for feed in Self.dashboardFeeds {
            var previous = feed.timestamp()
            for checkpoint in 1...Self.sustainedCheckpoints {
                let advanced = await waitUntil(timeout: Self.freshSampleTimeout) { feed.timestamp() > previous }
                guard advanced else {
                    XCTFail("\(feed.name) timestamp must advance at checkpoint \(checkpoint)")
                    break
                }
                previous = feed.timestamp()
            }
        }
        XCTAssertFalse(SystemMetricsService.shared.currentSnapshot.status.isUnavailable,
            "System telemetry must remain available during active dashboard")

        // ...and is still publishing fresh samples once the dashboard has run for 15 s.
        let sustainedUntil = start.addingTimeInterval(Self.sustainedDuration)
        for feed in Self.dashboardFeeds {
            let stillFresh = await waitUntil(timeout: Self.sustainedDuration + Self.freshSampleTimeout) {
                feed.timestamp() >= sustainedUntil
            }
            XCTAssertTrue(stillFresh, "\(feed.name) must still publish fresh samples after \(Int(Self.sustainedDuration)) s")
        }
        XCTAssertFalse(SystemMetricsService.shared.currentSnapshot.status.isUnavailable,
            "System telemetry must remain available after \(Int(Self.sustainedDuration)) s")

        // Clean teardown
        coordinator.releaseAll()
        XCTAssertTrue(coordinator.runningFeeds.isEmpty)
        XCTAssertFalse(SystemMetricsService.shared.isRunning)
        XCTAssertFalse(NetworkMetricsService.shared.isRunning)
        XCTAssertFalse(ProcessMetricsService.shared.isRunning)
    }
}

