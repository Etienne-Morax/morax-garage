import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("BuildArtifactFinder")
struct BuildArtifactFinderTests {
    private let finder = BuildArtifactFinder()

    @Test("finds git-ignored dependency and build folders")
    func findsIgnoredDependencyAndBuildFolders() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "node_modules/\n.next/\n", trackedFiles: ["src/app.ts": "app"])
            try ClaudePurgeFixture.write("module", to: repo.appendingPathComponent("node_modules/left-pad/index.js"))
            try ClaudePurgeFixture.write("cache", to: repo.appendingPathComponent(".next/cache/data"))

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.map(\.relativePath) == [".next", "node_modules"])
        }
    }

    @Test("skips an artifact-named folder git does not ignore")
    func skipsArtifactNamedFolderGitDoesNotIgnore() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "node_modules/\n", trackedFiles: ["build/release.sh": "#!/bin/sh"])
            try ClaudePurgeFixture.write("generated", to: repo.appendingPathComponent("build/output.bin"))

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.isEmpty)
        }
    }

    @Test("skips an ignored folder that holds force-added tracked files")
    func skipsIgnoredFolderHoldingTrackedFiles() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "dist/\n")
            try ClaudePurgeFixture.write("keep", to: repo.appendingPathComponent("dist/keep.txt"))
            try ClaudePurgeFixture.git(["add", "--force", "dist/keep.txt"], in: repo)
            try ClaudePurgeFixture.git(["commit", "--quiet", "-m", "force-add"], in: repo)
            try ClaudePurgeFixture.write("bundle", to: repo.appendingPathComponent("dist/bundle.js"))

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.isEmpty)
        }
    }

    @Test("finds artifacts nested in monorepo packages without descending into them")
    func findsNestedMonorepoArtifacts() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "node_modules/\n", trackedFiles: ["apps/web/package.json": "{}"])
            try ClaudePurgeFixture.write("react", to: repo.appendingPathComponent("apps/web/node_modules/react/index.js"))
            try ClaudePurgeFixture.write("nested", to: repo.appendingPathComponent("node_modules/a/node_modules/b/index.js"))

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.map(\.relativePath) == ["apps/web/node_modules", "node_modules"])
        }
    }

    @Test("skips a symlinked artifact folder")
    func skipsSymlinkedArtifactFolder() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            let shared = root.appendingPathComponent("shared_node_modules")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "node_modules\n")
            try ClaudePurgeFixture.write("shared", to: shared.appendingPathComponent("pkg/index.js"))
            try FileManager.default.createSymbolicLink(at: repo.appendingPathComponent("node_modules"), withDestinationURL: shared)

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.isEmpty)
        }
    }

    @Test("ignores git-ignored folders whose name is not a known build artifact")
    func ignoresUnknownIgnoredFolders() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "secrets/\n.env.local\n")
            try ClaudePurgeFixture.write("key", to: repo.appendingPathComponent("secrets/api.key"))

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.isEmpty)
        }
    }

    @Test("leaves nested repositories alone")
    func leavesNestedRepositoriesAlone() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "dist/\n")
            let nested = repo.appendingPathComponent("vendor/lib")
            try ClaudePurgeFixture.makeRepository(at: nested, gitignore: "", trackedFiles: ["dist/lib.js": "tracked in the nested repo"])

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.isEmpty)
        }
    }

    @Test("skips a folder whose tracked files git spells with another case")
    func skipsFolderWhoseTrackedFilesDifferByCase() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "build/\n")
            try ClaudePurgeFixture.write("keep", to: repo.appendingPathComponent("Build/keep.txt"))
            try ClaudePurgeFixture.git(["add", "--force", "build/keep.txt"], in: repo)
            try ClaudePurgeFixture.git(["commit", "--quiet", "-m", "keep"], in: repo)

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.isEmpty)
        }
    }

    @Test("reports leftover purge tombstones")
    func reportsLeftoverPurgeTombstones() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let repo = root.appendingPathComponent("repo")
            try ClaudePurgeFixture.makeRepository(at: repo, gitignore: "node_modules/\n")
            try ClaudePurgeFixture.write("half deleted", to: repo.appendingPathComponent(".morax-purge-1234/pkg/index.js"))

            let artifacts = await finder.findArtifacts(in: repo)

            #expect(artifacts.map(\.relativePath) == [".morax-purge-1234"])
        }
    }

    @Test("finds nothing outside a git work tree")
    func findsNothingOutsideGitWorkTree() async throws {
        try await TestFixtures.withTempDirectoryAsync { root in
            let folder = root.appendingPathComponent("plain")
            try ClaudePurgeFixture.write("module", to: folder.appendingPathComponent("node_modules/pkg/index.js"))

            let artifacts = await finder.findArtifacts(in: folder)

            #expect(artifacts.isEmpty)
        }
    }
}
