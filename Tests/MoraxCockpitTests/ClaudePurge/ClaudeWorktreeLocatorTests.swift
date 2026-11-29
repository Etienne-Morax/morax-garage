import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("ClaudeWorktreeLocator")
struct ClaudeWorktreeLocatorTests {
    @Test("reports registered worktrees with their lease state")
    func reportsRegisteredWorktreesWithLeaseState() throws {
        try TestFixtures.withTempDirectory { root in
            let folder = root.appendingPathComponent("repo/.claude/worktrees")
            let pooled = try ClaudePurgeFixture.makeFakeWorktree(named: "calm-pool-1a2b3c", in: folder)
            let leased = try ClaudePurgeFixture.makeFakeWorktree(named: "busy-lease-4d5e6f", in: folder)
            let registry = try ClaudePurgeFixture.writeRegistry(in: root, entries: [
                ("calm-pool-1a2b3c", pooled.path, nil),
                ("busy-lease-4d5e6f", leased.path, "local_123")
            ])

            let found = ClaudeWorktreeLocator(registryURL: registry, fallbackProjectRoots: []).locate()

            #expect(found.count == 2)
            #expect(found.first { $0.url.lastPathComponent == "calm-pool-1a2b3c" }?.lease == .pool)
            #expect(found.first { $0.url.lastPathComponent == "busy-lease-4d5e6f" }?.lease == .session)
            #expect(found.first { $0.url.lastPathComponent == "calm-pool-1a2b3c" }?.displayName == "repo/calm-pool-1a2b3c")
        }
    }

    @Test("finds worktrees the registry does not list in the same folder")
    func findsUnregisteredSiblingWorktrees() throws {
        try TestFixtures.withTempDirectory { root in
            let folder = root.appendingPathComponent("repo/.claude/worktrees")
            let registered = try ClaudePurgeFixture.makeFakeWorktree(named: "known-111111", in: folder)
            try ClaudePurgeFixture.makeFakeWorktree(named: "agent-a2b3c4d5", in: folder)
            let registry = try ClaudePurgeFixture.writeRegistry(in: root, entries: [
                ("known-111111", registered.path, "local_1")
            ])

            let found = ClaudeWorktreeLocator(registryURL: registry, fallbackProjectRoots: []).locate()

            #expect(found.first { $0.url.lastPathComponent == "agent-a2b3c4d5" }?.lease == .unregistered)
        }
    }

    @Test("ignores folders without a .git marker")
    func ignoresFoldersWithoutGitMarker() throws {
        try TestFixtures.withTempDirectory { root in
            let folder = root.appendingPathComponent("repo/.claude/worktrees")
            let registered = try ClaudePurgeFixture.makeFakeWorktree(named: "real-222222", in: folder)
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("not-a-worktree"), withIntermediateDirectories: true)
            let registry = try ClaudePurgeFixture.writeRegistry(in: root, entries: [
                ("real-222222", registered.path, nil)
            ])

            let found = ClaudeWorktreeLocator(registryURL: registry, fallbackProjectRoots: []).locate()

            #expect(found.map(\.url.lastPathComponent) == ["real-222222"])
        }
    }

    @Test("ignores registry paths outside a .claude/worktrees folder")
    func ignoresRegistryPathsOutsideClaudeWorktreeFolders() throws {
        try TestFixtures.withTempDirectory { root in
            let stray = root.appendingPathComponent("elsewhere/project")
            try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
            try ClaudePurgeFixture.write("gitdir: /x\n", to: stray.appendingPathComponent(".git"))
            let registry = try ClaudePurgeFixture.writeRegistry(in: root, entries: [
                ("project", stray.path, nil)
            ])

            let found = ClaudeWorktreeLocator(registryURL: registry, fallbackProjectRoots: []).locate()

            #expect(found.isEmpty)
        }
    }

    @Test("falls back to project roots when the registry is unreadable")
    func fallsBackToProjectRootsWhenRegistryIsUnreadable() throws {
        try TestFixtures.withTempDirectory { root in
            let projects = root.appendingPathComponent("Projects")
            try ClaudePurgeFixture.makeFakeWorktree(named: "cli-worktree", in: projects.appendingPathComponent("app/.claude/worktrees"))
            let registry = root.appendingPathComponent("git-worktrees.json")
            try ClaudePurgeFixture.write("{ not json", to: registry)

            let found = ClaudeWorktreeLocator(registryURL: registry, fallbackProjectRoots: [projects]).locate()

            #expect(found.map(\.url.lastPathComponent) == ["cli-worktree"])
            #expect(found.first?.lease == .unregistered)
        }
    }

    @Test("reports each worktree once when the registry and project roots overlap")
    func reportsEachWorktreeOnce() throws {
        try TestFixtures.withTempDirectory { root in
            let projects = root.appendingPathComponent("Projects")
            let worktree = try ClaudePurgeFixture.makeFakeWorktree(named: "shared-333333", in: projects.appendingPathComponent("app/.claude/worktrees"))
            let registry = try ClaudePurgeFixture.writeRegistry(in: root, entries: [
                ("shared-333333", worktree.path, "local_9")
            ])

            let found = ClaudeWorktreeLocator(registryURL: registry, fallbackProjectRoots: [projects]).locate()

            #expect(found.count == 1)
            #expect(found.first?.lease == .session)
        }
    }
}
