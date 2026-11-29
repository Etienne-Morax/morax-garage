import Foundation

/// The signed-in Morax One user's tokens. Kept only in the login keychain of this Mac.
public struct MoraxOneSession: Codable, Sendable, Equatable {
    /// Refresh this long before the access token expires, so a request never carries a dying token.
    public static let refreshMargin: TimeInterval = 120

    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?
    public let email: String?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?, email: String?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.email = email
    }

    init(tokens: TokenResponse, receivedAt: Date) {
        self.init(
            accessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken,
            expiresAt: tokens.expiresIn.map { receivedAt.addingTimeInterval(TimeInterval($0)) }
                ?? UnverifiedJWTClaims.expiry(in: tokens.accessToken),
            email: UnverifiedJWTClaims.email(in: tokens.idToken) ?? UnverifiedJWTClaims.email(in: tokens.accessToken)
        )
    }

    public func needsRefresh(at date: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(date) < Self.refreshMargin
    }
}

/// Reads JWT payload claims without checking the signature. Only for display (email) and
/// as an expiry hint; Morax One verifies every token it receives.
enum UnverifiedJWTClaims {
    static func email(in token: String?) -> String? {
        guard let email = payload(of: token)?["email"] as? String, !email.isEmpty else { return nil }
        return email
    }

    static func expiry(in token: String?) -> Date? {
        guard let seconds = payload(of: token)?["exp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func payload(of token: String?) -> [String: Any]? {
        guard let token else { return nil }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let data = MoraxOnePKCE.base64URLDecoded(String(parts[1])) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

public protocol MoraxOneSessionStoring: Sendable {
    func load() -> MoraxOneSession?
    @discardableResult func save(_ session: MoraxOneSession) -> Bool
    @discardableResult func clear() -> Bool
}

/// One generic-password item holding the session as JSON, never synchronised off this Mac.
public struct KeychainMoraxOneSessionStore: MoraxOneSessionStoring {
    public static let service = "com.morax.garage.morax-one"
    private let secret = KeychainSecret(service: service, account: "oauth-session", isDeviceOnly: true)

    public init() {}

    public func load() -> MoraxOneSession? {
        guard let json = secret.read() else { return nil }
        return try? JSONDecoder().decode(MoraxOneSession.self, from: Data(json.utf8))
    }

    @discardableResult
    public func save(_ session: MoraxOneSession) -> Bool {
        guard let data = try? JSONEncoder().encode(session), let json = String(data: data, encoding: .utf8) else { return false }
        return secret.write(json)
    }

    @discardableResult
    public func clear() -> Bool { secret.delete() }
}

/// Keychain calls can block on an access prompt (a rebuilt, re-signed app), so they run off
/// the main actor, on one serial queue: a save queued before a clear always lands before it.
final class MoraxOneSessionVault: Sendable {
    private let store: any MoraxOneSessionStoring
    private let queue = DispatchQueue(label: "com.morax.garage.morax-one.session")

    init(store: any MoraxOneSessionStoring) {
        self.store = store
    }

    func load() async -> MoraxOneSession? {
        await run { [store] in store.load() }
    }

    @discardableResult
    func save(_ session: MoraxOneSession) async -> Bool {
        await run { [store] in store.save(session) }
    }

    @discardableResult
    func clear() async -> Bool {
        await run { [store] in store.clear() }
    }

    private func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
