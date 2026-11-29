import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("PermanentRemover")
struct PermanentRemoverTests {
    private func makeRemover(logsIn directory: URL) -> PermanentRemover {
        PermanentRemover(operationLog: OperationLog(customLogDirectory: directory.appendingPathComponent("logs")))
    }

    @Test("deletes a folder inside the allowed root and logs it")
    func deletesFolderInsideAllowedRootAndLogsIt() throws {
        try TestFixtures.withTempDirectory { root in
            let worktree = root.appendingPathComponent("wt")
            let target = worktree.appendingPathComponent("node_modules")
            try ClaudePurgeFixture.write("module", to: target.appendingPathComponent("pkg/index.js"))
            let log = OperationLog(customLogDirectory: root.appendingPathComponent("logs"))

            try PermanentRemover(operationLog: log).remove(target, within: worktree)

            #expect(!ClaudePurgeFixture.exists(target))
            #expect(ClaudePurgeFixture.exists(worktree))
            #expect(try FileManager.default.contentsOfDirectory(atPath: worktree.path).isEmpty)
            #expect(log.readEntries().contains { $0.action == "DELETE" && $0.outcome == "SUCCESS" && $0.absolutePath == target.path })
        }
    }

    @Test("deletes a single file")
    func deletesSingleFile() throws {
        try TestFixtures.withTempDirectory { root in
            let versions = root.appendingPathComponent("versions")
            let target = versions.appendingPathComponent("2.1.300")
            try ClaudePurgeFixture.writeBlob(byteCount: 64, to: target)

            try makeRemover(logsIn: root).remove(target, within: versions)

            #expect(!ClaudePurgeFixture.exists(target))
        }
    }

    @Test("refuses a symbolic link and leaves its target alone")
    func refusesSymbolicLink() throws {
        try TestFixtures.withTempDirectory { root in
            let worktree = root.appendingPathComponent("wt")
            let outside = root.appendingPathComponent("outside")
            try ClaudePurgeFixture.write("precious", to: outside.appendingPathComponent("file.txt"))
            try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
            let link = worktree.appendingPathComponent("node_modules")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

            #expect(throws: PermanentRemoverError.symbolicLink(link.path)) {
                try makeRemover(logsIn: root).remove(link, within: worktree)
            }
            #expect(ClaudePurgeFixture.exists(outside.appendingPathComponent("file.txt")))
        }
    }

    @Test("refuses a path that leaves the allowed root")
    func refusesPathLeavingAllowedRoot() throws {
        try TestFixtures.withTempDirectory { root in
            let worktree = root.appendingPathComponent("wt")
            let outside = root.appendingPathComponent("outside")
            try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
            try ClaudePurgeFixture.write("precious", to: outside.appendingPathComponent("file.txt"))
            let escaping = worktree.appendingPathComponent("../outside")

            #expect(throws: PermanentRemoverError.self) {
                try makeRemover(logsIn: root).remove(escaping, within: worktree)
            }
            #expect(ClaudePurgeFixture.exists(outside.appendingPathComponent("file.txt")))
        }
    }

    @Test("refuses a target reached through a symlinked parent folder")
    func refusesTargetThroughSymlinkedParent() throws {
        try TestFixtures.withTempDirectory { root in
            let worktree = root.appendingPathComponent("wt")
            let outside = root.appendingPathComponent("outside")
            try ClaudePurgeFixture.write("precious", to: outside.appendingPathComponent("node_modules/file.txt"))
            try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: worktree.appendingPathComponent("apps"), withDestinationURL: outside)

            #expect(throws: PermanentRemoverError.self) {
                try makeRemover(logsIn: root).remove(worktree.appendingPathComponent("apps/node_modules"), within: worktree)
            }
            #expect(ClaudePurgeFixture.exists(outside.appendingPathComponent("node_modules/file.txt")))
        }
    }

    @Test("refuses to delete the allowed root itself")
    func refusesAllowedRootItself() throws {
        try TestFixtures.withTempDirectory { root in
            let worktree = root.appendingPathComponent("wt")
            try ClaudePurgeFixture.write("code", to: worktree.appendingPathComponent("main.swift"))

            #expect(throws: PermanentRemoverError.self) {
                try makeRemover(logsIn: root).remove(worktree, within: worktree)
            }
            #expect(ClaudePurgeFixture.exists(worktree.appendingPathComponent("main.swift")))
        }
    }
}
