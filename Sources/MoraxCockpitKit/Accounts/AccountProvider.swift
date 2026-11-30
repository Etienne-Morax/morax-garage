import Foundation

/// Where one external account stands on this Mac, shown in Settings > Comptes.
public enum AccountConnectionState: Equatable, Sendable {
    case checking
    /// The tool the account needs is missing; `installCommand` is what to run.
    case notInstalled(installCommand: String)
    /// Installed (or nothing to install) but not signed in; `hint` says how.
    case notConnected(hint: String)
    case connected(detail: String?)
    case error(String)

    public var label: String {
        switch self {
        case .checking: return String(localized: "Vérification…")
        case .notInstalled: return String(localized: "Non installé")
        case .notConnected: return String(localized: "Non connecté")
        case .connected: return String(localized: "Connecté")
        case .error: return String(localized: "Erreur")
        }
    }

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

public enum AccountProviderID: String, CaseIterable, Sendable {
    case claudeSubscription
    case higgsfield
    case metaMuse
    case openAI
    case anthropicAPI
    case usageCockpit
}

/// One external account the app can read from. The app never holds a third-party
/// session token: CLI-based accounts stay signed in inside their own CLI, and keys the
/// user pastes live in the Keychain.
@MainActor
public protocol AccountProvider: AnyObject {
    var id: AccountProviderID { get }
    var displayName: String { get }
    /// One line on what the account is used for.
    var purpose: String { get }
    var state: AccountConnectionState { get }
    /// Re-reads the state. Never prompts and never signs in.
    func refresh() async
}

/// Pure mapping from what is observed on this Mac to an account state.
public enum AccountStateResolver {
    public static func higgsfield(cliPath: String?, credit: HiggsfieldCreditState) -> AccountConnectionState {
        guard cliPath != nil else { return .notInstalled(installCommand: HiggsfieldCLI.installCommand) }
        switch credit {
        case .loading:
            return .checking
        case .live(let snapshot), .stale(let snapshot, _):
            return .connected(detail: snapshot.plan.map { String(localized: "Forfait \($0)") })
        case .workspaceRequired:
            return .connected(detail: String(localized: "Workspace à choisir"))
        case .unauthenticated:
            return .notConnected(hint: String(localized: "Lancez `\(HiggsfieldCLI.loginCommand)` : la connexion se fait dans le navigateur."))
        case .cliUnavailable:
            return .notInstalled(installCommand: HiggsfieldCLI.installCommand)
        case .disabled:
            return .checking
        case .timeout:
            return .error(String(localized: "Le CLI Higgsfield ne répond pas."))
        case .malformedResponse(let reason), .error(let reason):
            return .error(reason)
        }
    }

    public static func claudeSubscription(
        claudeCodePresent: Bool,
        bridgeInstalled: Bool,
        snapshot: ClaudeRateLimitSnapshot?
    ) -> AccountConnectionState {
        guard claudeCodePresent else {
            return .notInstalled(installCommand: String(localized: "Installez Claude Code et connectez-le à votre abonnement Claude."))
        }
        guard bridgeInstalled else {
            return .notConnected(hint: String(localized: "Désactivé. L'activer ajoute une ligne d'état à Claude Code (avec votre accord) ; aucune connexion Claude.ai n'est demandée."))
        }
        guard let snapshot, !snapshot.isEmpty else {
            return .connected(detail: String(localized: "En attente d'une réponse dans une session Claude Code (Pro, Max ou Ultra)."))
        }
        let parts = [
            snapshot.fiveHour.map { String(localized: "5 h : \(Int($0.usedPercentage.rounded())) %") },
            snapshot.sevenDay.map { String(localized: "7 j : \(Int($0.usedPercentage.rounded())) %") },
        ].compactMap { $0 }
        return .connected(detail: parts.joined(separator: " · "))
    }

    public static func metaMuse(cliPath: String?, hasSessionsFolder: Bool) -> AccountConnectionState {
        guard cliPath != nil else { return .notInstalled(installCommand: MetaMuseCLI.installHint) }
        guard hasSessionsFolder else {
            return .notConnected(hint: String(localized: "Lancez `\(MetaMuseCLI.loginCommand)`, puis une première session."))
        }
        return .connected(detail: nil)
    }

    public static var openAIMissingKeyHint: String { String(localized: "Collez une clé admin d'organisation (sk-admin-…) dans les réglages OpenAI.") }
    public static var anthropicMissingKeyHint: String { String(localized: "Collez une clé Admin API (sk-ant-admin…) d'une organisation Console dans les réglages Anthropic. Les comptes Console individuels n'y ont pas accès.") }

    public static func adminKey(hasKey: Bool, missingKeyHint: String) -> AccountConnectionState {
        hasKey ? .connected(detail: String(localized: "Clé admin au trousseau")) : .notConnected(hint: missingKeyHint)
    }

    public static func openAI(hasAdminKey: Bool) -> AccountConnectionState {
        adminKey(hasKey: hasAdminKey, missingKeyHint: openAIMissingKeyHint)
    }

    public static func usageCockpit(baseURL: URL?, hasKey: Bool) -> AccountConnectionState {
        guard baseURL != nil, hasKey else {
            return .notConnected(hint: String(localized: "Serveur auto-hébergé : renseignez son URL et sa clé dans Compteurs IA > Avancé."))
        }
        return .connected(detail: baseURL?.host)
    }
}

/// Commands of the official Higgsfield CLI. The formula lives in Higgsfield's tap.
public enum HiggsfieldCLI {
    public static let installCommand = "brew install higgsfield-ai/tap/higgsfield"
    public static let loginCommand = "higgsfield auth login"
    public static let loginArguments = ["auth", "login"]
    public static let logoutArguments = ["auth", "logout"]
    public static let binaryNames = ["higgsfield", "hf"]
}

public enum MetaMuseCLI {
    public static var installHint: String { String(localized: "Installez le CLI Muse de Meta, puis relancez la vérification.") }
    public static let loginCommand = "muse login"
}
