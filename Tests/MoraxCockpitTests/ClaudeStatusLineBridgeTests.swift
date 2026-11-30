import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("Claude rate limit snapshot")
struct ClaudeRateLimitSnapshotTests {
    private let now = Date(timeIntervalSince1970: 1_738_400_000)

    @Test("reads both windows as percentages with epoch-second resets")
    func readsBothWindows() throws {
        let json = #"{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},"seven_day":{"used_percentage":41.2,"resets_at":1738857600}}"#
        let snapshot = try #require(ClaudeRateLimitSnapshot.parse(Data(json.utf8), capturedAt: now, now: now))

        #expect(snapshot.fiveHour == ClaudeRateLimitWindow(usedPercentage: 23.5, resetsAt: Date(timeIntervalSince1970: 1_738_425_600)))
        #expect(snapshot.sevenDay?.usedPercentage == 41.2)
    }

    @Test("drops a window whose reset time has passed")
    func dropsExpiredWindow() throws {
        let json = #"{"five_hour":{"used_percentage":90,"resets_at":1738300000},"seven_day":{"used_percentage":10,"resets_at":1738857600}}"#
        let snapshot = try #require(ClaudeRateLimitSnapshot.parse(Data(json.utf8), capturedAt: now, now: now))

        #expect(snapshot.fiveHour == nil)
        #expect(snapshot.sevenDay != nil)
    }

    @Test("an unreadable file gives no snapshot")
    func unreadable() {
        #expect(ClaudeRateLimitSnapshot.parse(Data("nope".utf8), capturedAt: now, now: now) == nil)
    }
}

@Suite("Claude status line bridge", .serialized)
struct ClaudeStatusLineBridgeTests {
    private func makeBridge() throws -> (ClaudeStatusLineBridge, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let bridge = ClaudeStatusLineBridge(
            settingsURL: root.appendingPathComponent(".claude/settings.json"),
            supportDirectory: root.appendingPathComponent("support")
        )
        return (bridge, root)
    }

    private func settings(_ bridge: ClaudeStatusLineBridge) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: bridge.settingsURL)) as? [String: Any] ?? [:]
    }

    @Test("install points the status line at the script and keeps every other setting")
    func installKeepsOtherSettings() throws {
        let (bridge, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"model":"opus","permissions":{"allow":["Bash(ls)"]}}"#.utf8).write(to: bridge.settingsURL)

        try bridge.install()

        let result = try settings(bridge)
        #expect(result["model"] as? String == "opus")
        #expect((result["permissions"] as? [String: Any])?["allow"] as? [String] == ["Bash(ls)"])
        let statusLine = try #require(result["statusLine"] as? [String: Any])
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == "'\(bridge.scriptURL.path)'")
        #expect(bridge.isInstalled)
        #expect(FileManager.default.isExecutableFile(atPath: bridge.scriptURL.path))
    }

    @Test("uninstall restores the status line the user had before")
    func uninstallRestoresPrevious() throws {
        let (bridge, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"statusLine":{"type":"command","command":"~/.claude/mine.sh","padding":2}}"#.utf8).write(to: bridge.settingsURL)

        try bridge.install()
        #expect((try settings(bridge)["statusLine"] as? [String: Any])?["padding"] as? Int == 2)
        try bridge.uninstall()

        let restored = try #require(try settings(bridge)["statusLine"] as? [String: Any])
        #expect(restored["command"] as? String == "~/.claude/mine.sh")
        #expect(restored["padding"] as? Int == 2)
        #expect(!bridge.isInstalled)
        #expect(!FileManager.default.fileExists(atPath: bridge.scriptURL.path))
    }

    @Test("uninstall removes the status line when there was none before")
    func uninstallRemovesWhenNoneBefore() throws {
        let (bridge, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"model":"opus"}"#.utf8).write(to: bridge.settingsURL)

        try bridge.install()
        try bridge.install() // idempotent: the previous status line must not become our own
        try bridge.uninstall()

        let result = try settings(bridge)
        #expect(result["statusLine"] == nil)
        #expect(result["model"] as? String == "opus")
    }

    @Test("uninstall leaves alone a status line the user changed since")
    func uninstallLeavesUserChange() throws {
        let (bridge, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        try bridge.install()
        try Data(#"{"statusLine":{"type":"command","command":"other.sh"}}"#.utf8).write(to: bridge.settingsURL)

        try bridge.uninstall()

        #expect((try settings(bridge)["statusLine"] as? [String: Any])?["command"] as? String == "other.sh")
    }

    @Test("unreadable settings are refused and left untouched")
    func refusesUnreadableSettings() throws {
        let (bridge, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = Data("{ // not json".utf8)
        try original.write(to: bridge.settingsURL)

        #expect(throws: ClaudeStatusLineBridge.BridgeError.unreadableSettings) { try bridge.install() }
        #expect(try Data(contentsOf: bridge.settingsURL) == original)
    }

    @Test("the script saves only rate_limits and still runs the previous status line")
    func scriptSavesOnlyRateLimitsAndChains() throws {
        let (bridge, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"statusLine":{"type":"command","command":"cat > /dev/null; echo mine"}}"#.utf8).write(to: bridge.settingsURL)
        try bridge.install()

        let input = #"{"cwd":"/secret/project","session_id":"abc","rate_limits":{"five_hour":{"used_percentage":12,"resets_at":4102444800}}}"#
        let output = try runScript(bridge.scriptURL, input: input)

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "mine")
        let saved = try String(contentsOf: bridge.stateURL, encoding: .utf8)
        #expect(saved.contains("five_hour"))
        #expect(!saved.contains("secret"))
        #expect(!saved.contains("session_id"))
    }

    @Test("input without rate_limits keeps the last saved limits")
    func scriptKeepsLastLimits() throws {
        let (bridge, root) = try makeBridge()
        defer { try? FileManager.default.removeItem(at: root) }
        try bridge.install()

        _ = try runScript(bridge.scriptURL, input: #"{"rate_limits":{"seven_day":{"used_percentage":5}}}"#)
        _ = try runScript(bridge.scriptURL, input: #"{"cwd":"/x"}"#)

        #expect(try String(contentsOf: bridge.stateURL, encoding: .utf8).contains("seven_day"))
    }

    @Test("a previous command with quotes survives quoting")
    func quotesPreviousCommand() {
        let script = ClaudeStatusLineBridge.script(stateURL: URL(fileURLWithPath: "/tmp/s.json"), previousCommand: "echo 'it''s'")

        #expect(script.contains(#"previous='echo '\''it'\'''\''s'\'''"#))
    }

    private func runScript(_ url: URL, input: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [url.path]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        return String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}

@Suite("Claude subscription account state")
struct ClaudeSubscriptionStateTests {
    @Test("states follow Claude Code, the user's consent and the saved limits")
    func states() {
        guard case .notInstalled = AccountStateResolver.claudeSubscription(claudeCodePresent: false, bridgeInstalled: false, snapshot: nil) else {
            Issue.record("no Claude Code should be notInstalled"); return
        }
        guard case .notConnected = AccountStateResolver.claudeSubscription(claudeCodePresent: true, bridgeInstalled: false, snapshot: nil) else {
            Issue.record("not enabled should be notConnected"); return
        }
        let waiting = AccountStateResolver.claudeSubscription(claudeCodePresent: true, bridgeInstalled: true, snapshot: nil)
        #expect(waiting.isConnected)
        let snapshot = ClaudeRateLimitSnapshot(
            fiveHour: ClaudeRateLimitWindow(usedPercentage: 23.5, resetsAt: nil),
            sevenDay: ClaudeRateLimitWindow(usedPercentage: 41.2, resetsAt: nil),
            capturedAt: Date()
        )
        #expect(AccountStateResolver.claudeSubscription(claudeCodePresent: true, bridgeInstalled: true, snapshot: snapshot)
            == .connected(detail: "5 h : 24 % · 7 j : 41 %"))
    }
}
