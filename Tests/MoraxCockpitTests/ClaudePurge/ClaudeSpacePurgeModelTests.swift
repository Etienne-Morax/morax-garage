import Foundation
import Testing
@testable import MoraxCockpitKit

@MainActor
@Suite("ClaudeSpacePurgeModel")
struct ClaudeSpacePurgeModelTests {
    private static let gigabyte: Int64 = 1_000_000_000

    /// A purge environment with no worktree and two shutdown simulators.
    private func makeModel(in root: URL, simulators: RecordingSimulatorControl) -> ClaudeSpacePurgeModel {
        let environment = ClaudePurgeEnvironment(
            worktreeLocator: ClaudeWorktreeLocator(registryURL: root.appendingPathComponent("absent.json"), fallbackProjectRoots: []),
            workingDirectories: FixedWorkingDirectories(paths: []),
            simulators: simulators,
            claudeVersions: ClaudeCodeVersionsLocator(versionsDirectory: root.appendingPathComponent("versions"), launcher: root.appendingPathComponent("claude")),
            derivedDataDirectory: root.appendingPathComponent("DerivedData"),
            operationLog: OperationLog(customLogDirectory: root.appendingPathComponent("logs")),
            now: { Date() }
        )
        return ClaudeSpacePurgeModel(service: ClaudeSpacePurgeService(environment: environment), afterPurge: {})
    }

    private func waitUntil(_ model: ClaudeSpacePurgeModel, reaches phase: ClaudeSpacePurgeModel.Phase) async {
        for _ in 0..<200 where model.phase != phase {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// A fresh temporary folder; the async fixture helper cannot take main-actor closures.
    private func makeTemporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("morax_purge_model_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static let devices = [
        SimulatorDevice(udid: "IPAD", name: "iPad Pro", isBooted: false, isAvailable: true, dataSizeBytes: 3 * gigabyte),
        SimulatorDevice(udid: "IPHONE", name: "iPhone 18", isBooted: false, isAvailable: true, dataSizeBytes: 2 * gigabyte)
    ]

    @Test("selects the default categories once the analysis is done")
    func selectsDefaultCategoriesAfterAnalysis() async throws {
        let root = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(in: root, simulators: RecordingSimulatorControl(devices: Self.devices))

        model.analyse()
        #expect(model.phase == .analysing)
        await waitUntil(model, reaches: .ready)

        #expect(model.phase == .ready)
        #expect(model.selection == [.simulators])
        #expect(model.selectedBytes == 5 * Self.gigabyte)
    }

    @Test("purges nothing from a category the user unticked")
    func purgesNothingFromUntickedCategory() async throws {
        let root = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let simulators = RecordingSimulatorControl(devices: Self.devices)
        let model = makeModel(in: root, simulators: simulators)
        model.analyse()
        await waitUntil(model, reaches: .ready)

        model.toggle(.simulators)
        model.purge()

        #expect(model.phase == .ready)
        #expect(await simulators.erasedUDIDs.isEmpty)
    }

    @Test("reports what was freed after a purge")
    func reportsWhatWasFreedAfterPurge() async throws {
        let root = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let simulators = RecordingSimulatorControl(devices: Self.devices)
        let model = makeModel(in: root, simulators: simulators)
        model.analyse()
        await waitUntil(model, reaches: .ready)

        model.purge()
        #expect(model.phase == .purging)
        await waitUntil(model, reaches: .finished)

        #expect(model.result?.freedBytes == 5 * Self.gigabyte)
        #expect(await simulators.erasedUDIDs.sorted() == ["IPAD", "IPHONE"])
    }
}
