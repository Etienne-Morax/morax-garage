import Foundation
@testable import MoraxCockpitKit

enum ProcessPathUsageTestSupport {
    struct TimedOut: Error {}

    /// Polls libproc until `condition` holds: a just-spawned child takes a moment to
    /// show up, longer on a loaded CI runner.
    static func waitUntil(timeout: TimeInterval = 10, _ condition: (ProcessPathUsage) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let usage = ProcessPathUsage.current(), condition(usage) { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw TimedOut()
    }

    static func waitUntilOpen(_ file: URL) async throws {
        let path = FilePaths.canonical(file)
        try await waitUntil { $0.openPaths.contains(path) }
    }

    static func waitUntilWorking(in folder: URL) async throws {
        let path = FilePaths.canonical(folder)
        try await waitUntil { $0.workingDirectories.contains(path) }
    }
}
