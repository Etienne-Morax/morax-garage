import XCTest
import Foundation
import Darwin
@testable import MoraxCockpitKit

/// « Sûr + à reconstruire » may only pick what really comes back by itself: never a
/// duplicate someone may point at, never a disk image made on this Mac.
final class SafeAndRebuildSelectionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("safe_rebuild_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func write(_ data: Data, to relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// Marks a file the way a browser does when it downloads it.
    private func quarantine(_ url: URL) {
        let value = "0081;6b06c2ac;Safari;"
        let result = value.withCString { setxattr(url.path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
        XCTAssertEqual(result, 0)
    }

    private func safeAndRebuildSelection(_ suggestions: [SpaceSuggestion]) -> [SpaceSuggestion] {
        SpaceSuggestionEngine.selecting(suggestions, tiers: [.safe, .rebuildCost]).filter(\.isSelected)
    }

    // MARK: - Duplicates

    func testDuplicatesAreReviewedOneByOneNeverBatchSelected() throws {
        let payload = Data((0..<200_000).map { UInt8($0 % 251) })
        _ = try write(payload, to: "Renders/final.mp4")
        _ = try write(payload, to: "Review/final.mp4")

        let duplicates = DuplicateFileScanner(minFileBytes: 100_000).scan(directories: [root])

        XCTAssertEqual(duplicates.count, 1)
        XCTAssertEqual(duplicates.first?.riskTier, .destructive)
        XCTAssertTrue(safeAndRebuildSelection(duplicates).isEmpty)
        XCTAssertTrue(SpaceSuggestionEngine.selecting(duplicates, tiers: [.safe]).allSatisfy { !$0.isSelected })
    }

    func testCopiesInsideDependencyFoldersAreNotDuplicates() throws {
        let payload = Data((0..<200_000).map { UInt8($0 % 241) })
        _ = try write(payload, to: "toolA/.venv/lib/site-packages/torch/libtorch.dylib")
        _ = try write(payload, to: "toolB/node_modules/pkg/libtorch.dylib")

        let duplicates = DuplicateFileScanner(minFileBytes: 100_000).scan(directories: [root])

        XCTAssertTrue(duplicates.isEmpty, "Libraries of installed tools are not the user's duplicates")
    }

    func testCachedDuplicatesFromOlderVersionAreReclassified() {
        let cached = SpaceSuggestion(
            id: "dup_0123456789abcdef",
            title: "Doublon : node",
            subtitle: "",
            source: .duplicates,
            sizeBytes: 300,
            itemCount: 3,
            riskTier: .rebuildCost,
            riskReason: "old",
            urls: [
                root.appendingPathComponent("runner1/externals/node"),
                root.appendingPathComponent("app/node_modules/x/node"),
                root.appendingPathComponent("runner2/externals/node")
            ],
            actionKind: .trashURLs,
            isSelected: true
        )

        let reclassified = DuplicateFileScanner.reclassifyCachedSuggestions([cached])

        XCTAssertEqual(reclassified.count, 1)
        XCTAssertEqual(reclassified[0].riskTier, .destructive)
        XCTAssertFalse(reclassified[0].isSelected)
        XCTAssertEqual(reclassified[0].urls.count, 2)
        XCTAssertEqual(reclassified[0].sizeBytes, 200)
        XCTAssertTrue(safeAndRebuildSelection(reclassified).isEmpty)
    }

    // MARK: - Installers

    func testLocallyMadeDiskImageIsNotOfferedAsReDownloadable() async throws {
        let local = try write(Data("img".utf8), to: "Downloads/Backup.dmg")
        let localPkg = try write(Data("pkg".utf8), to: "Downloads/Build.pkg")
        let downloaded = try write(Data("img".utf8), to: "Downloads/Installer.dmg")
        quarantine(downloaded)

        let items = await InstallerScanner().scan(customSearchDirectories: [root.appendingPathComponent("Downloads")])
        let tiers = Dictionary(uniqueKeysWithValues: items.map { ($0.url.lastPathComponent, $0.riskTier) })

        XCTAssertEqual(tiers[local.lastPathComponent], .destructive)
        XCTAssertEqual(tiers[localPkg.lastPathComponent], .destructive)
        XCTAssertEqual(tiers[downloaded.lastPathComponent], .rebuildCost)
    }

    func testLargeDiskImageOutsideDownloadsNeedsQuarantineToBeRebuildable() throws {
        let local = try write(Data("img".utf8), to: "Documents/Encrypted.dmg")
        let downloaded = try write(Data("img".utf8), to: "Documents/Xcode.dmg")
        quarantine(downloaded)
        let old = Date().addingTimeInterval(-200 * 86_400)
        let nodes = [local, downloaded].map {
            StorageNode(url: $0, name: $0.lastPathComponent, logicalSizeBytes: 2_000_000_000,
                        allocatedSizeBytes: 2_000_000_000, isDirectory: false, modifiedDate: old)
        }
        let tree = StorageNode(url: root, name: "Root", isDirectory: true, children: nodes)

        let suggestions = SpaceSuggestionEngine(minLargeFileBytes: 1_000).buildSuggestions(
            cleanupSnapshots: [:], storageRoot: tree, aiModels: [], apps: [], extras: []
        )
        let tiers = Dictionary(uniqueKeysWithValues: suggestions.map { ($0.title, $0.riskTier) })

        XCTAssertEqual(tiers["Encrypted.dmg"], .destructive)
        XCTAssertEqual(tiers["Xcode.dmg"], .rebuildCost)
        XCTAssertEqual(safeAndRebuildSelection(suggestions).map(\.title), ["Xcode.dmg"])
    }

    // MARK: - Blocked paths

    func testPathBlockedByOneScannerIsNotReadmittedByAnother() {
        let derived = root.appendingPathComponent("DerivedData/App-abc")
        let now = Date()
        let blocked = FileItem(url: derived, sizeBytes: 50_000_000, modifiedDate: now,
                               category: .devXcodeDerivedData, riskTier: .blocked)
        let unaware = FileItem(url: derived, sizeBytes: 50_000_000, modifiedDate: now,
                               category: .devXcodeDerivedData, riskTier: .safe)
        let inside = FileItem(url: derived.appendingPathComponent("Build"), sizeBytes: 50_000_000, modifiedDate: now,
                              category: .devXcodeDerivedData, riskTier: .safe)

        let suggestions = SpaceSuggestionEngine(minCleanupGroupBytes: 1).buildSuggestions(
            cleanupSnapshots: [
                ScannerType.dev.id: .init(scanDate: now, items: [blocked]),
                ScannerType.recurring.id: .init(scanDate: now, items: [unaware, inside])
            ],
            storageRoot: nil, aiModels: [], apps: [], extras: []
        )

        XCTAssertTrue(suggestions.flatMap(\.urls).isEmpty, "A blocked path must never come back through another scanner")
    }

    func testPluginCacheHeldOpenByAProcessIsBlocked() async throws {
        let claudeHome = root.appendingPathComponent("claude-home")
        let held = try write(Data("server".utf8), to: "claude-home/plugins/cache/mkt/plugin/server.js")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        process.arguments = ["-f", held.path]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        try await ProcessPathUsageTestSupport.waitUntilOpen(held)

        let items = await ClaudeCodeScanner().scan(projectRoots: [], claudeHome: claudeHome)

        let cache = items.first { $0.category == .claudePluginCache }
        XCTAssertEqual(cache?.riskTier, .blocked)
    }
}
