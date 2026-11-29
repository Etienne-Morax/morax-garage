import XCTest
import Foundation
@testable import MoraxCockpitKit

/// Build output a live process uses (a dev server's cwd, a session at a repository root,
/// a file held open) must never be offered: trashing it breaks the running process.
final class DevArtefactInUseTests: XCTestCase {
    private var root: URL!
    private var children: [Process] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dev_in_use_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for child in children where child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    /// A Node-style project with node_modules and dist.
    private func makeProject(_ relativePath: String) throws -> URL {
        let project = root.appendingPathComponent(relativePath)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: project.appendingPathComponent("node_modules/pkg"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: project.appendingPathComponent("dist"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        try Data("module".utf8).write(to: project.appendingPathComponent("node_modules/pkg/index.js"))
        try Data("bundle".utf8).write(to: project.appendingPathComponent("dist/app.js"))
        return project
    }

    /// Starts a real child process; callers wait until libproc reports it.
    @discardableResult
    private func spawn(_ executable: String, _ arguments: [String], cwd: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        children.append(process)
        return process
    }

    private func scan() async -> [FileItem] {
        await DevArtefactScanner().scan(projectRoots: [root], includeXcodeDerivedData: false, includeGlobalCaches: false)
    }

    private func tiers(_ items: [FileItem], under project: URL) -> [String: RiskTier] {
        Dictionary(
            items.filter { $0.url.deletingLastPathComponent().lastPathComponent == project.lastPathComponent }
                .map { ($0.url.lastPathComponent, $0.riskTier) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func testArtefactsOfProjectWhereAProcessRunsAreBlocked() async throws {
        let busy = try makeProject("BusyApp")
        let idle = try makeProject("IdleApp")
        try spawn("/bin/sleep", ["60"], cwd: busy.appendingPathComponent("node_modules"))
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: busy.appendingPathComponent("node_modules"))

        let items = await scan()

        let busyTiers = tiers(items, under: busy)
        XCTAssertEqual(busyTiers["node_modules"], .blocked)
        XCTAssertEqual(busyTiers["dist"], .blocked)
        let idleTiers = tiers(items, under: idle)
        XCTAssertEqual(idleTiers["node_modules"], .rebuildCost)
        XCTAssertEqual(idleTiers["dist"], .safe)
    }

    func testDevServerAtProjectRootBlocksItsBuildOutput() async throws {
        let app = try makeProject("DevServer")
        try spawn("/bin/sleep", ["60"], cwd: app)
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: app)

        let items = await scan()

        XCTAssertEqual(tiers(items, under: app)["node_modules"], .blocked)
        XCTAssertEqual(tiers(items, under: app)["dist"], .blocked)
        let blocked = items.filter { $0.riskTier == .blocked }
        XCTAssertTrue(blocked.allSatisfy { $0.riskReason == DevArtefactScanner.inUseReason })
        XCTAssertTrue(blocked.allSatisfy { !$0.isSelected })
    }

    func testSessionAtRepositoryRootProtectsNestedPackages() async throws {
        let web = try makeProject("Monorepo/apps/web")
        let repo = root.appendingPathComponent("Monorepo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try spawn("/bin/sleep", ["60"], cwd: repo)
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: repo)

        let items = await scan()

        XCTAssertEqual(tiers(items, under: web)["node_modules"], .blocked)
    }

    func testProcessAboveTheRepositoryDoesNotBlockIt() async throws {
        let app = try makeProject("Folder/Repo")
        try FileManager.default.createDirectory(at: app.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try spawn("/bin/sleep", ["60"], cwd: root.appendingPathComponent("Folder"))
        try await ProcessPathUsageTestSupport.waitUntilWorking(in: root.appendingPathComponent("Folder"))

        let items = await scan()

        XCTAssertEqual(tiers(items, under: app)["node_modules"], .rebuildCost)
    }

    func testFileHeldOpenInsideArtefactBlocksIt() async throws {
        let app = try makeProject("Watched")
        let held = app.appendingPathComponent("dist/app.js")
        // cwd outside the project: only the open file ties the process to it.
        try spawn("/usr/bin/tail", ["-f", held.path], cwd: URL(fileURLWithPath: "/"))
        try await ProcessPathUsageTestSupport.waitUntilOpen(held)

        let items = await scan()

        XCTAssertEqual(tiers(items, under: app)["dist"], .blocked)
        XCTAssertEqual(tiers(items, under: app)["node_modules"], .rebuildCost)
    }

    func testUnreadableProcessListBlocksEverything() {
        let item = FileItem(
            url: root.appendingPathComponent("P/node_modules"),
            sizeBytes: 10,
            modifiedDate: Date(),
            category: .devNodeModules,
            riskTier: .rebuildCost
        )
        let guarded = DevArtefactScanner.guarding(item, project: root.appendingPathComponent("P"), usage: nil)
        XCTAssertEqual(guarded.riskTier, .blocked)
        XCTAssertEqual(guarded.riskReason, DevArtefactScanner.unknownUsageReason)
    }
}
