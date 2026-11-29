import XCTest
import Foundation
@testable import MoraxCockpitKit

/// Emptying the Trash may only ever delete what Morax put there, re-checked right before:
/// the real Trash is never touched here, every test works in an injected fake one.
final class MoraxTrashLedgerTests: XCTestCase {
    private var root: URL!
    private var fakeTrash: URL!
    private var ledger: MoraxTrashLedger!
    private var children: [Process] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ledger_\(UUID().uuidString)")
        fakeTrash = root.appendingPathComponent("FakeTrash")
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        ledger = MoraxTrashLedger(fileURL: root.appendingPathComponent("ledger.json"))
    }

    override func tearDownWithError() throws {
        for child in children where child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    /// Moves into the fake Trash, like `FileManager.trashItem` would.
    private var fakeTrasher: TrashService.FileTrasher {
        let trash = fakeTrash!
        return { url in
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
    }

    private func makeFile(_ name: String, bytes: Int = 1_000) throws -> URL {
        let url = root.appendingPathComponent("Work/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        return url
    }

    private func trashThroughService(_ urls: [URL]) throws {
        let service = TrashService(operationLog: OperationLog(customLogDirectory: root.appendingPathComponent("logs")), fileTrasher: fakeTrasher, ledger: ledger)
        for url in urls {
            _ = try service.trashItem(url: url, scanRoot: nil)
        }
    }

    private func emptier(usage: ProcessPathUsage? = .nothingInUse, removed: LockedURLs = LockedURLs()) -> MoraxTrashEmptier {
        MoraxTrashEmptier(
            ledger: ledger,
            trashDirectory: fakeTrash,
            remover: { url in
                removed.append(url)
                try FileManager.default.removeItem(at: url)
            },
            usage: { usage },
            freeSpace: { nil }
        )
    }

    // MARK: - Recording

    func testTrashServiceRecordsEachMoveWithIdentity() throws {
        let file = try makeFile("render.mov", bytes: 4_096)
        try trashThroughService([file])

        let entries = ledger.entries()
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.originalPath, file.path)
        XCTAssertEqual(entry.trashedPath, fakeTrash.appendingPathComponent("render.mov").path)
        XCTAssertEqual(entry.identity, FileIdentity.read(entry.trashedURL))
        XCTAssertGreaterThan(entry.sizeBytes, 0)
    }

    func testServiceWithoutLedgerRecordsNothing() throws {
        let file = try makeFile("a.bin")
        let service = TrashService(operationLog: OperationLog(customLogDirectory: root.appendingPathComponent("logs")), fileTrasher: fakeTrasher)
        _ = try service.trashItem(url: file, scanRoot: nil)
        XCTAssertTrue(ledger.entries().isEmpty)
    }

    func testUnreadableLedgerIsNeverOverwritten() throws {
        try Data("not json".utf8).write(to: ledger.fileURL)
        let file = try makeFile("a.bin")
        try trashThroughService([file])
        XCTAssertEqual(try String(contentsOf: ledger.fileURL, encoding: .utf8), "not json")
    }

    // MARK: - Emptying

    func testEmptiesOnlyLedgerEntriesAndLeavesTheRestOfTheTrash() throws {
        let mine = try makeFile("cache.bin", bytes: 2_000)
        try trashThroughService([mine])
        // Something the user trashed themselves: not in the ledger.
        let users = fakeTrash.appendingPathComponent("Syncthing")
        try FileManager.default.createDirectory(at: users, withIntermediateDirectories: true)

        let removed = LockedURLs()
        let sut = emptier(removed: removed)
        let plan = sut.plan()
        XCTAssertEqual(plan.readyCount, 1, "skipped: \(plan.skipped.map(\.reason)) \(plan.skipped.map(\.entry.trashedPath))")
        let result = try sut.empty(plan, confirmation: TrashEmptyConfirmation(count: plan.readyCount, bytes: plan.readyBytes))

        XCTAssertEqual(result.deletedCount, 1)
        XCTAssertEqual(removed.urls.map(\.lastPathComponent), ["cache.bin"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: users.path))
        XCTAssertTrue(ledger.entries().isEmpty)
    }

    func testNothingIsDeletedWithoutMatchingConfirmation() throws {
        try trashThroughService([try makeFile("a.bin"), try makeFile("b.bin")])
        let removed = LockedURLs()
        let sut = emptier(removed: removed)
        let plan = sut.plan()

        XCTAssertThrowsError(try sut.empty(plan, confirmation: TrashEmptyConfirmation(count: 1, bytes: plan.readyBytes)))
        XCTAssertThrowsError(try sut.empty(plan, confirmation: TrashEmptyConfirmation(count: 2, bytes: plan.readyBytes + 1)))
        XCTAssertTrue(removed.urls.isEmpty)
        XCTAssertEqual(ledger.entries().count, 2)
    }

    func testMissingAndReplacedEntriesAreSkippedAndReported() throws {
        let gone = try makeFile("restored.bin")
        let swapped = try makeFile("swapped.bin")
        let kept = try makeFile("kept.bin")
        try trashThroughService([gone, swapped, kept])
        // User put one back, and something else now sits where another was.
        try FileManager.default.removeItem(at: fakeTrash.appendingPathComponent("restored.bin"))
        let swappedInTrash = fakeTrash.appendingPathComponent("swapped.bin")
        try FileManager.default.removeItem(at: swappedInTrash)
        try Data("other".utf8).write(to: swappedInTrash)

        let removed = LockedURLs()
        let sut = emptier(removed: removed)
        let plan = sut.plan()
        let result = try sut.empty(plan, confirmation: TrashEmptyConfirmation(count: plan.readyCount, bytes: plan.readyBytes))

        XCTAssertEqual(result.deletedCount, 1)
        XCTAssertEqual(result.skippedMissing, 1)
        XCTAssertEqual(result.skippedChanged, 1)
        XCTAssertEqual(removed.urls.map(\.lastPathComponent), ["kept.bin"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: swappedInTrash.path), "A replaced item is never deleted")
        XCTAssertTrue(ledger.entries().isEmpty, "Untrustworthy entries are forgotten, never retried")
    }

    func testItemHeldOpenByALiveProcessIsLeftInPlace() async throws {
        let folder = root.appendingPathComponent("Work/AppSupport")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("index".utf8).write(to: folder.appendingPathComponent("index.db"))
        try trashThroughService([folder])
        let heldFile = fakeTrash.appendingPathComponent("AppSupport/index.db")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        process.arguments = ["-f", heldFile.path]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        children.append(process)
        try await ProcessPathUsageTestSupport.waitUntilOpen(heldFile)

        let removed = LockedURLs()
        let sut = MoraxTrashEmptier(ledger: ledger, trashDirectory: fakeTrash,
                                    remover: { removed.append($0); try FileManager.default.removeItem(at: $0) },
                                    freeSpace: { nil })
        let plan = sut.plan()

        XCTAssertEqual(plan.readyCount, 0)
        XCTAssertEqual(plan.skipped.map(\.reason), [.inUse])
        XCTAssertThrowsError(try sut.empty(plan, confirmation: TrashEmptyConfirmation(count: 0, bytes: 0)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: heldFile.path))
        XCTAssertEqual(ledger.entries().count, 1, "An item in use stays in the ledger for a later try")
    }

    func testItemThatBecomesInUseAfterThePlanIsSkipped() throws {
        let file = try makeFile("late.bin")
        try trashThroughService([file])
        let trashed = fakeTrash.appendingPathComponent("late.bin")
        let usage = LockedUsage()
        let removed = LockedURLs()
        let sut = MoraxTrashEmptier(ledger: ledger, trashDirectory: fakeTrash,
                                    remover: { removed.append($0) },
                                    usage: { usage.value }, freeSpace: { nil })
        let plan = sut.plan()
        XCTAssertEqual(plan.readyCount, 1)

        usage.value = ProcessPathUsage(workingDirectories: [], openPaths: [FilePaths.canonical(trashed)])
        let result = try sut.empty(plan, confirmation: TrashEmptyConfirmation(count: 1, bytes: plan.readyBytes))

        XCTAssertEqual(result.deletedCount, 0)
        XCTAssertEqual(result.skippedInUse, 1)
        XCTAssertTrue(removed.urls.isEmpty)
    }

    func testUnknownProcessStateCountsAsInUse() throws {
        try trashThroughService([try makeFile("a.bin")])
        let plan = emptier(usage: nil).plan()
        XCTAssertEqual(plan.readyCount, 0)
        XCTAssertEqual(plan.skipped.map(\.reason), [.inUse])
    }

    func testEntryOutsideTheTrashIsNeverDeleted() throws {
        let outside = try makeFile("live.bin")
        let identity = try XCTUnwrap(FileIdentity.read(outside))
        // A forged or stale entry pointing at live data.
        let entry = TrashLedgerEntry(originalPath: outside.path, trashedPath: outside.path, sizeBytes: 10, trashedAt: Date(), identity: identity)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([entry]).write(to: ledger.fileURL)

        let plan = emptier().plan()

        XCTAssertEqual(plan.readyCount, 0)
        XCTAssertEqual(plan.skipped.map(\.reason), [.outsideTrash])
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    // MARK: - Sheet model

    @MainActor
    func testModelPlansThenEmptiesOnlyAfterConfirmation() async throws {
        try trashThroughService([try makeFile("a.bin"), try makeFile("b.bin")])
        let removed = LockedURLs()
        let model = MoraxTrashModel(emptier: emptier(removed: removed))

        model.refresh()
        try await waitFor { model.phase == .ready }
        XCTAssertEqual(model.plan?.readyCount, 2)
        XCTAssertTrue(model.canEmpty)
        XCTAssertTrue(model.confirmationPrompt?.contains("2 élément(s)") == true)
        XCTAssertTrue(removed.urls.isEmpty, "Planning deletes nothing")

        model.emptyConfirmed()
        try await waitFor { model.phase == .finished }
        XCTAssertEqual(removed.urls.count, 2)
        XCTAssertTrue(model.summary?.headline.hasPrefix("2 élément(s) supprimé(s)") == true)
        XCTAssertFalse(model.canEmpty)
    }

    @MainActor
    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out")
    }

    // MARK: - Wording

    func testFrenchSummaryCountsExactly() {
        let result = TrashEmptyResult(deletedCount: 3, deletedBytes: 3_000_000, skippedMissing: 1, skippedChanged: 0,
                                      skippedInUse: 2, skippedOutsideTrash: 0, failedCount: 1, measuredFreedBytes: nil)
        let summary = TrashEmptySummary(result: result)
        XCTAssertTrue(summary.headline.hasPrefix("3 élément(s) supprimé(s) définitivement"))
        XCTAssertEqual(summary.details.count, 3)
        XCTAssertTrue(summary.details[0].hasPrefix("2 élément(s) laissé(s) : encore utilisé(s)"))
    }
}

final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    func append(_ url: URL) { lock.withLock { stored.append(url) } }
    var urls: [URL] { lock.withLock { stored } }
}

final class LockedUsage: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ProcessPathUsage? = ProcessPathUsage.nothingInUse
    var value: ProcessPathUsage? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
