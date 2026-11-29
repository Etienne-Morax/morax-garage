import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("Claude purge probes")
struct ClaudePurgeProbesTests {
    @Test("reports the working directory of a running process")
    func reportsWorkingDirectoryOfRunningProcess() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let folder = root.appendingPathComponent("busy worktree")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sleep")
            child.arguments = ["30"]
            child.currentDirectoryURL = folder
            try child.run()
            defer { child.terminate() }

            let directories = await ProcessWorkingDirectoryProbe().workingDirectories()

            #expect(directories?.contains(ClaudePurgeFixture.realPath(folder)) == true)
        }
    }

    @Test("reports the executable of a running process")
    func reportsExecutableOfRunningProcess() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }

        let executables = await ProcessWorkingDirectoryProbe().executablePaths()

        #expect(executables?.contains(ClaudePurgeFixture.realPath(URL(fileURLWithPath: "/bin/sleep"))) == true)
    }

    @Test("matches working directories whatever their letter case")
    func matchesWorkingDirectoriesWhateverTheirCase() {
        let cwds: Set<String> = ["/Users/me/repo/.claude/worktrees/WT-One/apps"]

        #expect(WorkingDirectoryUse.isInUse("/Users/me/repo/.claude/worktrees/wt-one", workingDirectories: cwds))
    }

    @Test("reads command output larger than a pipe buffer")
    func readsCommandOutputLargerThanPipeBuffer() async throws {
        let output = try await PipedCommand.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "head -c 200000 /dev/zero | tr '\\000' a"],
            timeout: 20
        )

        #expect(output.status == 0)
        #expect(output.standardOutput.count == 200_000)
    }

    @Test("runs more commands at once than the shared thread pool holds")
    func runsMoreCommandsAtOnceThanThePoolHolds() async throws {
        // GCD gives one QoS class at most 64 threads (kern.wq_max_constrained_threads).
        let count = 96
        let statuses = try await withThrowingTaskGroup(of: Int32.self) { group in
            for _ in 0..<count {
                group.addTask {
                    try await PipedCommand.run(
                        URL(fileURLWithPath: "/bin/sh"),
                        arguments: ["-c", "echo out; echo err >&2"],
                        timeout: 60
                    ).status
                }
            }
            return try await group.reduce(into: [Int32]()) { $0.append($1) }
        }

        #expect(statuses.count == count)
        #expect(statuses.allSatisfy { $0 == 0 })
    }

    @Test("treats a process working inside a folder as using it")
    func treatsProcessInsideFolderAsUsingIt() {
        let cwds: Set<String> = ["/Users/me/repo/.claude/worktrees/wt/apps/web"]

        #expect(WorkingDirectoryUse.isInUse("/Users/me/repo/.claude/worktrees/wt", workingDirectories: cwds))
        #expect(WorkingDirectoryUse.isInUse("/Users/me/repo/.claude/worktrees/wt/apps/web", workingDirectories: cwds))
    }

    @Test("does not confuse a sibling folder sharing a name prefix")
    func doesNotConfuseSiblingWithSharedPrefix() {
        let cwds: Set<String> = ["/Users/me/repo/.claude/worktrees/wt2"]

        #expect(!WorkingDirectoryUse.isInUse("/Users/me/repo/.claude/worktrees/wt", workingDirectories: cwds))
    }

    @Test("parses simulators from simctl JSON")
    func parsesSimulatorsFromSimctlJSON() throws {
        let json = """
        {"devices": {
          "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
            {"udid": "AAA", "name": "iPhone 18 Pro", "state": "Booted", "isAvailable": true, "dataPathSize": 5320000000},
            {"udid": "BBB", "name": "iPad Pro", "state": "Shutdown", "isAvailable": true, "dataPathSize": 5090000000},
            {"udid": "CCC", "name": "Old iPhone", "state": "Shutdown", "isAvailable": false, "availabilityError": "runtime profile not found"},
            {"name": "broken entry"}
          ]
        }}
        """

        let devices = try SimctlSimulatorControl.parseDevices(Data(json.utf8))

        #expect(devices.count == 3)
        #expect(devices[0] == SimulatorDevice(udid: "AAA", name: "iPhone 18 Pro", isBooted: true, isAvailable: true, dataSizeBytes: 5_320_000_000))
        #expect(devices[1].isBooted == false)
        #expect(devices[2] == SimulatorDevice(udid: "CCC", name: "Old iPhone", isBooted: false, isAvailable: false, dataSizeBytes: 0))
    }

    @Test("rejects simctl output that is not a device listing")
    func rejectsSimctlOutputThatIsNotDeviceListing() {
        #expect(throws: (any Error).self) {
            try SimctlSimulatorControl.parseDevices(Data("[]".utf8))
        }
    }

    @Test("counts files inside hidden folders")
    func countsFilesInsideHiddenFolders() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let modules = root.appendingPathComponent("node_modules")
            try ClaudePurgeFixture.writeBlob(byteCount: 512 * 1024, to: modules.appendingPathComponent(".pnpm/react@19/index.js"))

            let sizes = await DiskUsageMeter().allocatedBytes(of: [modules])

            #expect((sizes[modules] ?? 0) >= 512 * 1024)
        }
    }

    @Test("does not count APFS clones, which free nothing when deleted")
    func doesNotCountClones() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let source = root.appendingPathComponent("store/pkg.bin")
            let modules = root.appendingPathComponent("node_modules")
            try ClaudePurgeFixture.writeBlob(byteCount: 512 * 1024, to: source)
            try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
            // FileManager clones on APFS, the way pnpm imports packages from its store.
            try FileManager.default.copyItem(at: source, to: modules.appendingPathComponent("pkg.bin"))

            let sizes = await DiskUsageMeter().allocatedBytes(of: [modules])

            #expect((sizes[modules] ?? 0) < 64 * 1024)
        }
    }

    @Test("does not count hard-linked files")
    func doesNotCountHardLinks() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let source = root.appendingPathComponent("store/pkg.bin")
            let modules = root.appendingPathComponent("node_modules")
            try ClaudePurgeFixture.writeBlob(byteCount: 512 * 1024, to: source)
            try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: source, to: modules.appendingPathComponent("pkg.bin"))

            let sizes = await DiskUsageMeter().allocatedBytes(of: [modules])

            #expect((sizes[modules] ?? 0) < 64 * 1024)
        }
    }

    @Test("measures real folders on disk")
    func measuresRealFoldersOnDisk() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let folder = root.appendingPathComponent("blob")
            try ClaudePurgeFixture.writeBlob(byteCount: 256 * 1024, to: folder.appendingPathComponent("data.bin"))

            let sizes = await DiskUsageMeter().allocatedBytes(of: [folder])

            #expect((sizes[folder] ?? 0) >= 256 * 1024)
        }
    }
}
