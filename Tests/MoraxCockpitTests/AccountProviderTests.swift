import XCTest
@testable import MoraxCockpitKit

final class AccountStateResolverTests: XCTestCase {
    func testHiggsfieldWithoutTheCLIAsksToInstallItFromTheTap() {
        let state = AccountStateResolver.higgsfield(cliPath: nil, credit: .live(snapshot()))

        XCTAssertEqual(state, .notInstalled(installCommand: "brew install higgsfield-ai/tap/higgsfield"))
    }

    func testHiggsfieldSignedOutPointsToTheCLILogin() {
        let state = AccountStateResolver.higgsfield(cliPath: "/opt/homebrew/bin/higgsfield", credit: .unauthenticated("no session"))

        guard case .notConnected(let hint) = state else { return XCTFail("expected notConnected, got \(state)") }
        XCTAssertTrue(hint.contains("higgsfield auth login"))
    }

    func testHiggsfieldWithCreditsIsConnectedAndShowsThePlan() {
        let state = AccountStateResolver.higgsfield(cliPath: "/opt/homebrew/bin/hf", credit: .live(snapshot(plan: "pro")))

        XCTAssertEqual(state, .connected(detail: "Forfait pro"))
    }

    func testHiggsfieldStaleCreditsStillCountAsConnected() {
        let state = AccountStateResolver.higgsfield(cliPath: "/x/hf", credit: .stale(snapshot(), reason: "timeout"))

        XCTAssertTrue(state.isConnected)
    }

    func testHiggsfieldNeedingAWorkspaceIsSignedIn() {
        let state = AccountStateResolver.higgsfield(cliPath: "/x/hf", credit: .workspaceRequired("pick one"))

        XCTAssertTrue(state.isConnected)
    }

    func testHiggsfieldCLIErrorsAreReported() {
        XCTAssertEqual(AccountStateResolver.higgsfield(cliPath: "/x/hf", credit: .error("boom")), .error("boom"))
        guard case .error = AccountStateResolver.higgsfield(cliPath: "/x/hf", credit: .timeout) else {
            return XCTFail("timeout should be an error")
        }
    }

    func testMetaMuseStates() {
        guard case .notInstalled = AccountStateResolver.metaMuse(cliPath: nil, hasSessionsFolder: true) else {
            return XCTFail("missing CLI should be notInstalled")
        }
        guard case .notConnected(let hint) = AccountStateResolver.metaMuse(cliPath: "/x/muse", hasSessionsFolder: false) else {
            return XCTFail("no sessions folder should be notConnected")
        }
        XCTAssertTrue(hint.contains("muse login"))
        XCTAssertTrue(AccountStateResolver.metaMuse(cliPath: "/x/muse", hasSessionsFolder: true).isConnected)
    }

    func testOpenAIIsConnectedOnlyWithAnAdminKey() {
        XCTAssertTrue(AccountStateResolver.openAI(hasAdminKey: true).isConnected)
        XCTAssertFalse(AccountStateResolver.openAI(hasAdminKey: false).isConnected)
    }

    func testUsageCockpitNeedsBothURLAndKey() {
        let url = URL(string: "https://cockpit.example")
        XCTAssertEqual(AccountStateResolver.usageCockpit(baseURL: url, hasKey: true), .connected(detail: "cockpit.example"))
        XCTAssertFalse(AccountStateResolver.usageCockpit(baseURL: url, hasKey: false).isConnected)
        XCTAssertFalse(AccountStateResolver.usageCockpit(baseURL: nil, hasKey: true).isConnected)
    }

    private func snapshot(plan: String? = nil) -> HiggsfieldCreditSnapshot {
        HiggsfieldCreditSnapshot(credits: 120, plan: plan, capturedAt: Date(timeIntervalSince1970: 0), isStale: false)
    }
}

@MainActor
final class AccountProviderTests: XCTestCase {
    func testOpenAIProviderReadsTheKeychainKey() async {
        let provider = AdminKeyAccountProvider.openAI(readKey: { "sk-admin-test" }, deleteKey: { true })
        await provider.refresh()

        XCTAssertTrue(provider.state.isConnected)
    }

    func testOpenAIProviderTreatsAnEmptyKeyAsSignedOut() async {
        let provider = AdminKeyAccountProvider.openAI(readKey: { "" }, deleteKey: { true })
        await provider.refresh()

        XCTAssertFalse(provider.state.isConnected)
    }

    func testOpenAIDisconnectRemovesTheKeyAndRefreshes() async {
        let keychain = FakeKeychain(value: "sk-admin-test")
        let provider = AdminKeyAccountProvider.openAI(readKey: { keychain.value }, deleteKey: { keychain.value = nil; return true })
        await provider.refresh()
        XCTAssertTrue(provider.state.isConnected)

        let removed = await provider.disconnect()

        XCTAssertTrue(removed)
        XCTAssertFalse(provider.state.isConnected)
    }

    func testMetaMuseProviderCombinesCLIAndSessionsFolder() async {
        let provider = MetaMuseAccountProvider(resolvePath: { "/x/muse" }, sessionsFolderExists: { false })
        await provider.refresh()

        guard case .notConnected = provider.state else { return XCTFail("expected notConnected, got \(provider.state)") }
        XCTAssertEqual(provider.cliPath, "/x/muse")
    }

    func testAnthropicProviderNeedsAnAdminKey() async {
        let keychain = FakeKeychain(value: nil)
        let provider = AdminKeyAccountProvider.anthropic(readKey: { keychain.value }, deleteKey: { keychain.value = nil; return true })
        await provider.refresh()
        guard case .notConnected(let hint) = provider.state else { return XCTFail("expected notConnected, got \(provider.state)") }
        XCTAssertTrue(hint.contains("sk-ant-admin"))

        keychain.value = "sk-ant-admin01-test"
        await provider.refresh()
        XCTAssertTrue(provider.state.isConnected)
        XCTAssertEqual(provider.id, .anthropicAPI)
    }

    func testUsageCockpitProviderNeedsURLAndKey() async {
        let provider = UsageCockpitAccountProvider(baseURL: { URL(string: "https://q.example") }, readKey: { "key" })
        await provider.refresh()

        XCTAssertEqual(provider.state, .connected(detail: "q.example"))
    }

    func testHiggsfieldProviderWithoutCLINeverCallsIt() async {
        let provider = HiggsfieldAccountProvider(creditService: HiggsfieldCreditService(executor: FailingExecutor()), resolvePath: { nil })
        await provider.refresh()

        XCTAssertEqual(provider.state, .notInstalled(installCommand: HiggsfieldCLI.installCommand))
        XCTAssertNil(provider.cliPath)
    }
}

final class TerminalCommandScriptTests: XCTestCase {
    func testQuotesEveryWordForZsh() {
        let script = TerminalCommandScript.contents(executable: "/opt/homebrew/bin/higgsfield", arguments: ["auth", "login"])

        XCTAssertEqual(script, "#!/bin/zsh\n'/opt/homebrew/bin/higgsfield' 'auth' 'login'\n")
    }

    func testEscapesSingleQuotesAndSpaces() {
        let script = TerminalCommandScript.contents(executable: "/Users/o'neil/My Tools/muse", arguments: ["login"])

        XCTAssertEqual(script, "#!/bin/zsh\n'/Users/o'\\''neil/My Tools/muse' 'login'\n")
    }

    func testWritesAnExecutableCommandFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try TerminalCommandScript.write(named: "login", executable: "/bin/echo", arguments: ["hi"], in: directory)

        XCTAssertEqual(url.lastPathComponent, "login.command")
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o700)
    }
}

private final class FakeKeychain: @unchecked Sendable {
    var value: String?
    init(value: String?) { self.value = value }
}

private struct FailingExecutor: HiggsfieldCommandExecuting {
    func resolveExecutablePath() -> String? { nil }
    func execute(arguments: [String], timeout: TimeInterval) async throws -> ProcessResult {
        XCTFail("the CLI must not run when it is not installed")
        return ProcessResult(exitCode: 1, standardOutput: "", standardError: "")
    }
}
