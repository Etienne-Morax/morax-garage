import Foundation
import Observation

/// Higgsfield, read through its official CLI. Sign-in and sign-out run in that CLI;
/// the app never reads its credentials file nor `higgsfield auth token`.
@MainActor
@Observable
public final class HiggsfieldAccountProvider: AccountProvider {
    public let id = AccountProviderID.higgsfield
    public let displayName = "Higgsfield"
    public var purpose: String { String(localized: "Crédits et forfait, via le CLI officiel `higgsfield`.") }
    public private(set) var state: AccountConnectionState = .checking
    public private(set) var cliPath: String?

    private let creditService: HiggsfieldCreditService
    private let resolvePath: @Sendable () -> String?

    public init(
        creditService: HiggsfieldCreditService = .shared,
        resolvePath: @escaping @Sendable () -> String? = {
            HiggsfieldCLI.binaryNames.lazy.compactMap { ToolRegistry.shared.resolveBinaryPath(name: $0) }.first
        }
    ) {
        self.creditService = creditService
        self.resolvePath = resolvePath
    }

    public func refresh() async {
        let resolve = resolvePath
        let path = await Task.detached { resolve() }.value
        cliPath = path
        guard path != nil else {
            state = AccountStateResolver.higgsfield(cliPath: nil, credit: .loading)
            return
        }
        state = .checking
        await creditService.refresh()
        state = AccountStateResolver.higgsfield(cliPath: path, credit: creditService.state)
    }

    /// Signs out of the CLI (`higgsfield auth logout`), then re-reads the state.
    @discardableResult
    public func disconnect() async -> Bool {
        guard let cliPath else { return false }
        let result = try? await ProcessRunner.shared.run(
            executableURL: URL(fileURLWithPath: cliPath),
            arguments: HiggsfieldCLI.logoutArguments,
            timeout: HiggsfieldCreditService.requestTimeout
        )
        await refresh()
        return result?.isSuccess == true
    }
}

/// Meta Muse: the `muse` CLI and its local sessions folder.
@MainActor
@Observable
public final class MetaMuseAccountProvider: AccountProvider {
    public let id = AccountProviderID.metaMuse
    public let displayName = "Meta Muse"
    public var purpose: String { String(localized: "Tokens des sessions Muse Code, lus dans les journaux locaux.") }
    public private(set) var state: AccountConnectionState = .checking
    public private(set) var cliPath: String?

    private let resolvePath: @Sendable () -> String?
    private let sessionsFolderExists: @Sendable () -> Bool

    public init(
        resolvePath: @escaping @Sendable () -> String? = { ToolRegistry.shared.resolveBinaryPath(name: "muse") },
        sessionsFolderExists: @escaping @Sendable () -> Bool = { MetaMuseService.defaultSessionsRoot() != nil }
    ) {
        self.resolvePath = resolvePath
        self.sessionsFolderExists = sessionsFolderExists
    }

    public func refresh() async {
        let resolve = resolvePath
        let hasSessions = sessionsFolderExists
        let (path, sessions) = await Task.detached { (resolve(), hasSessions()) }.value
        cliPath = path
        state = AccountStateResolver.metaMuse(cliPath: path, hasSessionsFolder: sessions)
    }
}

/// An API organisation read with an admin key the user pasted, kept in the Keychain
/// (OpenAI organisation costs, Anthropic Admin API costs).
@MainActor
@Observable
public final class AdminKeyAccountProvider: AccountProvider {
    public let id: AccountProviderID
    public let displayName: String
    public let purpose: String
    public private(set) var state: AccountConnectionState = .checking

    private let missingKeyHint: String
    private let readKey: @Sendable () -> String?
    private let deleteKey: @Sendable () -> Bool

    public init(
        id: AccountProviderID,
        displayName: String,
        purpose: String,
        missingKeyHint: String,
        readKey: @escaping @Sendable () -> String?,
        deleteKey: @escaping @Sendable () -> Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.purpose = purpose
        self.missingKeyHint = missingKeyHint
        self.readKey = readKey
        self.deleteKey = deleteKey
    }

    public static func openAI(
        readKey: @escaping @Sendable () -> String? = { OpenAIAdminCredentials.read() },
        deleteKey: @escaping @Sendable () -> Bool = { OpenAIAdminCredentials.write("") }
    ) -> AdminKeyAccountProvider {
        AdminKeyAccountProvider(
            id: .openAI,
            displayName: "OpenAI API",
            purpose: String(localized: "Montant facturé ce mois, avec une clé admin d'organisation."),
            missingKeyHint: AccountStateResolver.openAIMissingKeyHint,
            readKey: readKey,
            deleteKey: deleteKey
        )
    }

    public static func anthropic(
        readKey: @escaping @Sendable () -> String? = { AnthropicAdminCredentials.read() },
        deleteKey: @escaping @Sendable () -> Bool = { AnthropicAdminCredentials.write("") }
    ) -> AdminKeyAccountProvider {
        AdminKeyAccountProvider(
            id: .anthropicAPI,
            displayName: "Anthropic API",
            purpose: String(localized: "Dépense API facturée ce mois (clients API, pas l'abonnement Claude), avec une clé Admin API."),
            missingKeyHint: AccountStateResolver.anthropicMissingKeyHint,
            readKey: readKey,
            deleteKey: deleteKey
        )
    }

    public func refresh() async {
        // Keychain reads run off the main actor: an access prompt must not freeze the UI.
        let read = readKey
        let hasKey = await Task.detached { !(read() ?? "").isEmpty }.value
        state = AccountStateResolver.adminKey(hasKey: hasKey, missingKeyHint: missingKeyHint)
    }

    /// Removes the admin key from the Keychain.
    @discardableResult
    public func disconnect() async -> Bool {
        let delete = deleteKey
        let removed = await Task.detached { delete() }.value
        await refresh()
        return removed
    }
}

/// The optional self-hosted usage-quota server (Claude, Codex, Gemini quotas).
@MainActor
@Observable
public final class UsageCockpitAccountProvider: AccountProvider {
    public let id = AccountProviderID.usageCockpit
    public var displayName: String { String(localized: "Serveur de quotas (avancé)") }
    public var purpose: String { String(localized: "Quotas Claude, Codex et Gemini depuis un serveur que vous hébergez.") }
    public private(set) var state: AccountConnectionState = .checking

    private let baseURL: @MainActor () -> URL?
    private let readKey: @Sendable () -> String?

    public init(
        baseURL: @escaping @MainActor () -> URL? = { AppSettings.shared.usageCockpitURL },
        readKey: @escaping @Sendable () -> String? = { UsageQuotaCredentials.read() }
    ) {
        self.baseURL = baseURL
        self.readKey = readKey
    }

    public func refresh() async {
        let read = readKey
        let hasKey = await Task.detached { !(read() ?? "").isEmpty }.value
        state = AccountStateResolver.usageCockpit(baseURL: baseURL(), hasKey: hasKey)
    }
}

/// The Claude Pro/Max/Ultra subscription limits, read from Claude Code's own status line
/// once the user turned the bridge on. Never a Claude.ai sign-in.
@MainActor
@Observable
public final class ClaudeSubscriptionAccountProvider: AccountProvider {
    public let id = AccountProviderID.claudeSubscription
    public var displayName: String { String(localized: "Abonnement Claude") }
    public var purpose: String { String(localized: "Limites officielles 5 h et 7 jours (Pro, Max), lues dans la ligne d'état de Claude Code.") }
    public private(set) var state: AccountConnectionState = .checking

    private let service: ClaudeRateLimitService

    public init(service: ClaudeRateLimitService = .shared) {
        self.service = service
    }

    public var isEnabled: Bool { service.isInstalled }

    public func refresh() async {
        await service.refresh()
        state = AccountStateResolver.claudeSubscription(
            claudeCodePresent: service.isClaudeCodePresent,
            bridgeInstalled: service.isInstalled,
            snapshot: service.snapshot
        )
    }

    public func enable() async throws {
        try await service.enable()
        await refresh()
    }

    public func disable() async throws {
        try await service.disable()
        await refresh()
    }
}
