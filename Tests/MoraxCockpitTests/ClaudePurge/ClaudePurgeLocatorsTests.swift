import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("Claude purge locators")
struct ClaudePurgeLocatorsTests {
    private let now = Date()
    private var twoDaysAgo: Date { now.addingTimeInterval(-2 * 24 * 3600) }
    private var threeDaysAgo: Date { now.addingTimeInterval(-3 * 24 * 3600) }

    @Test("keeps the Claude Code version the launcher runs and the newest one")
    func keepsLauncherVersionAndNewestVersion() throws {
        try TestFixtures.withTempDirectory { root in
            let versions = root.appendingPathComponent("versions")
            let oldest = versions.appendingPathComponent("2.1.300")
            let current = versions.appendingPathComponent("2.1.312")
            let newest = versions.appendingPathComponent("2.1.318")
            try ClaudePurgeFixture.writeBlob(byteCount: 1024, to: oldest)
            try ClaudePurgeFixture.writeBlob(byteCount: 1024, to: current)
            try ClaudePurgeFixture.writeBlob(byteCount: 1024, to: newest)
            try ClaudePurgeFixture.setModificationDate(threeDaysAgo, of: oldest)
            try ClaudePurgeFixture.setModificationDate(twoDaysAgo, of: current)
            let launcher = root.appendingPathComponent("bin/claude")
            try FileManager.default.createDirectory(at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: launcher, withDestinationURL: current)

            let stale = ClaudeCodeVersionsLocator(versionsDirectory: versions, launcher: launcher).staleVersions()

            #expect(stale.map(\.lastPathComponent) == ["2.1.300"])
        }
    }

    @Test("removes no Claude Code version when the launcher cannot be resolved")
    func removesNoVersionWithoutLauncher() throws {
        try TestFixtures.withTempDirectory { root in
            let versions = root.appendingPathComponent("versions")
            try ClaudePurgeFixture.writeBlob(byteCount: 1024, to: versions.appendingPathComponent("2.1.300"))
            try ClaudePurgeFixture.writeBlob(byteCount: 1024, to: versions.appendingPathComponent("2.1.318"))

            let stale = ClaudeCodeVersionsLocator(versionsDirectory: versions, launcher: root.appendingPathComponent("bin/claude")).staleVersions()

            #expect(stale.isEmpty)
        }
    }

    @Test("offers only entries untouched for longer than the cutoff")
    func offersOnlyStaleTempEntries() throws {
        try TestFixtures.withTempDirectory { root in
            let tempRoot = root.appendingPathComponent("claude-501")
            let stale = tempRoot.appendingPathComponent("-Users-me-old-project")
            let fresh = tempRoot.appendingPathComponent("-Users-me-live-project")
            let mixed = tempRoot.appendingPathComponent("dd-archive")
            try ClaudePurgeFixture.write("out", to: stale.appendingPathComponent("session/tasks/a.output"))
            try ClaudePurgeFixture.write("out", to: fresh.appendingPathComponent("session/tasks/b.output"))
            try ClaudePurgeFixture.write("log", to: mixed.appendingPathComponent("Logs/Build/today.log"))
            try ClaudePurgeFixture.age(stale, to: twoDaysAgo)
            try ClaudePurgeFixture.age(mixed, to: twoDaysAgo)
            try ClaudePurgeFixture.setModificationDate(now, of: mixed.appendingPathComponent("Logs/Build/today.log"))

            let entries = StaleEntriesLocator.staleEntries(in: tempRoot, untouchedSince: now.addingTimeInterval(-24 * 3600))

            #expect(entries.map(\.lastPathComponent) == ["-Users-me-old-project"])
        }
    }

    @Test("returns nothing for a missing folder")
    func returnsNothingForMissingFolder() {
        TestFixtures.withTempDirectory { root in
            let entries = StaleEntriesLocator.staleEntries(in: root.appendingPathComponent("absent"), untouchedSince: now)

            #expect(entries.isEmpty)
        }
    }

    @Test("newest modification date looks inside nested folders")
    func newestModificationDateLooksInsideNestedFolders() throws {
        try TestFixtures.withTempDirectory { root in
            let folder = root.appendingPathComponent("project")
            try ClaudePurgeFixture.write("x", to: folder.appendingPathComponent("a/b/c.txt"))
            try ClaudePurgeFixture.age(folder, to: threeDaysAgo)
            try ClaudePurgeFixture.setModificationDate(twoDaysAgo, of: folder.appendingPathComponent("a/b/c.txt"))

            let newest = StaleEntriesLocator.newestModificationDate(of: folder)

            #expect(abs((newest ?? .distantPast).timeIntervalSince(twoDaysAgo)) < 1)
        }
    }
}
