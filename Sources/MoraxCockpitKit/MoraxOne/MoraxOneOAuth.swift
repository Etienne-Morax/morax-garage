import Foundation

/// Sends one request and returns the HTTP response; injectable so tests never touch the network.
public typealias MoraxOneTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum MoraxOneHTTP {
    public static let requestTimeout: TimeInterval = 15

    /// No cookies, no cache, no redirects: every Morax One call carries its own bearer token
    /// or authorization code, and neither may be replayed to another URL.
    public static func urlSessionTransport(base: URLSessionConfiguration = .ephemeral) -> MoraxOneTransport {
        let configuration = (base.copy() as? URLSessionConfiguration) ?? .ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: RedirectRefusingDelegate(), delegateQueue: nil)
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }
}

/// Answers every redirect with "do not follow": the 3xx response itself is returned.
private final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// OAuth 2.1 authorization server metadata (RFC 8414), validated against the configured issuer.
public struct MoraxOneAuthorizationServer: Sendable, Equatable, Decodable {
    public let issuer: String
    public let authorizationEndpoint: URL
    public let tokenEndpoint: URL
    public let codeChallengeMethodsSupported: [String]?

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case codeChallengeMethodsSupported = "code_challenge_methods_supported"
    }

    public init(issuer: String, authorizationEndpoint: URL, tokenEndpoint: URL, codeChallengeMethodsSupported: [String]?) {
        self.issuer = issuer
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.codeChallengeMethodsSupported = codeChallengeMethodsSupported
    }

    /// The RFC 8414 location first (well-known segment before the issuer path), then the
    /// issuer-relative forms Supabase Auth also serves.
    public static func discoveryURLs(for issuer: URL) -> [URL] {
        var rfc8414 = URLComponents()
        rfc8414.scheme = issuer.scheme
        rfc8414.host = issuer.host(percentEncoded: false)
        rfc8414.port = issuer.port
        let issuerPath = issuer.path(percentEncoded: false)
        let suffix = issuerPath == "/" ? "" : String(issuerPath.trimmingSuffix("/"))
        rfc8414.path = "/.well-known/oauth-authorization-server" + suffix
        return [
            rfc8414.url,
            issuer.appending(path: ".well-known/oauth-authorization-server"),
            issuer.appending(path: ".well-known/openid-configuration")
        ].compactMap { $0 }
    }

    /// Same issuer, https endpoints on the issuer's host, and S256 whenever methods are listed.
    public func isValid(for configuredIssuer: URL) -> Bool {
        let expected = configuredIssuer.absoluteString.trimmingSuffix("/")
        guard issuer.trimmingSuffix("/") == expected else { return false }
        let host = configuredIssuer.host(percentEncoded: false)?.lowercased()
        let endpointsAreSafe = [authorizationEndpoint, tokenEndpoint].allSatisfy {
            $0.scheme?.lowercased() == "https" && $0.host(percentEncoded: false)?.lowercased() == host
        }
        guard endpointsAreSafe else { return false }
        guard let methods = codeChallengeMethodsSupported else { return true }
        return methods.contains(MoraxOnePKCE.challengeMethod)
    }
}

public enum MoraxOneAuthorizationError: Error, Equatable, Sendable {
    /// Morax One could not be reached (discovery or token exchange); worth trying later.
    case unreachable
    /// The token endpoint refused the authorization code.
    case exchangeRefused
    case unexpectedCallback
    case stateMismatch
    case denied(String)
    case missingCode
}

/// Outcome of a call to the token endpoint. `refused` means the grant will never work
/// again (revoked, expired or unknown: OAuth answers 400 or 401); `unreachable` means try
/// again later, including any other 4xx a proxy or a paused project could return.
public enum MoraxOneTokenOutcome: Sendable, Equatable {
    case session(MoraxOneSession)
    case refused
    case unreachable
}

/// Authorization code + PKCE for a public client: no secret, the verifier proves the caller.
public struct MoraxOneOAuthClient: Sendable {
    public let configuration: MoraxOneConfiguration
    private let transport: MoraxOneTransport
    private let now: @Sendable () -> Date

    public init(configuration: MoraxOneConfiguration, transport: @escaping MoraxOneTransport, now: @escaping @Sendable () -> Date = Date.init) {
        self.configuration = configuration
        self.transport = transport
        self.now = now
    }

    public func discover() async throws -> MoraxOneAuthorizationServer {
        for url in MoraxOneAuthorizationServer.discoveryURLs(for: configuration.issuer) {
            var request = URLRequest(url: url, timeoutInterval: MoraxOneHTTP.requestTimeout)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await transport(request), response.statusCode == 200,
                  let server = try? JSONDecoder().decode(MoraxOneAuthorizationServer.self, from: data),
                  server.isValid(for: configuration.issuer) else { continue }
            return server
        }
        throw MoraxOneAuthorizationError.unreachable
    }

    public func authorizationURL(server: MoraxOneAuthorizationServer, challenge: String, state: String) -> URL? {
        guard var components = URLComponents(url: server.authorizationEndpoint, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = (components.queryItems ?? []) + [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: MoraxOneConfiguration.redirectURI),
            URLQueryItem(name: "scope", value: MoraxOneConfiguration.scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: MoraxOnePKCE.challengeMethod)
        ]
        return components.url
    }

    /// The `code` carried by the redirect, once the redirect and its `state` are the expected ones.
    public static func authorizationCode(from callback: URL, expectedState: String) throws -> String {
        guard callback.scheme?.lowercased() == MoraxOneConfiguration.callbackScheme,
              callback.host(percentEncoded: false) == "oauth",
              callback.path(percentEncoded: false) == "/callback",
              let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems else {
            throw MoraxOneAuthorizationError.unexpectedCallback
        }
        let value = { (name: String) in items.first { $0.name == name }?.value }
        guard value("state") == expectedState else { throw MoraxOneAuthorizationError.stateMismatch }
        if let error = value("error") { throw MoraxOneAuthorizationError.denied(error) }
        guard let code = value("code"), !code.isEmpty else { throw MoraxOneAuthorizationError.missingCode }
        return code
    }

    public func exchange(code: String, verifier: String, server: MoraxOneAuthorizationServer) async -> MoraxOneTokenOutcome {
        await requestTokens(server: server, previousRefreshToken: nil, form: [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", MoraxOneConfiguration.redirectURI),
            ("client_id", configuration.clientID),
            ("code_verifier", verifier)
        ])
    }

    /// Supabase rotates refresh tokens: the new one replaces the old, which is kept only
    /// when the response carries none.
    public func refresh(_ refreshToken: String, server: MoraxOneAuthorizationServer) async -> MoraxOneTokenOutcome {
        await requestTokens(server: server, previousRefreshToken: refreshToken, form: [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", configuration.clientID)
        ])
    }

    private func requestTokens(server: MoraxOneAuthorizationServer, previousRefreshToken: String?,
                               form: [(String, String)]) async -> MoraxOneTokenOutcome {
        var request = URLRequest(url: server.tokenEndpoint, timeoutInterval: MoraxOneHTTP.requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Self.formEncoded(form).utf8)
        guard let (data, response) = try? await transport(request) else { return .unreachable }
        switch response.statusCode {
        case 200:
            guard let tokens = try? JSONDecoder().decode(TokenResponse.self, from: data), !tokens.accessToken.isEmpty else {
                return .unreachable
            }
            return .session(MoraxOneSession(
                tokens: tokens.withRefreshToken(fallback: previousRefreshToken),
                receivedAt: now()
            ))
        case 400, 401:
            return .refused
        default:
            return .unreachable
        }
    }

    private static let formValueCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
    )

    static func formEncoded(_ pairs: [(String, String)]) -> String {
        pairs.map { name, value in
            let encode = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: formValueCharacters) ?? "" }
            return "\(encode(name))=\(encode(value))"
        }.joined(separator: "&")
    }
}

/// Token endpoint response (RFC 6749 §5.1).
struct TokenResponse: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    let idToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case idToken = "id_token"
    }

    init(accessToken: String, refreshToken: String?, expiresIn: Int?, idToken: String?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
        self.idToken = idToken
    }

    func withRefreshToken(fallback: String?) -> TokenResponse {
        guard refreshToken?.isEmpty ?? true else { return self }
        return TokenResponse(accessToken: accessToken, refreshToken: fallback, expiresIn: expiresIn, idToken: idToken)
    }
}

private extension StringProtocol {
    func trimmingSuffix(_ suffix: String) -> String {
        var value = String(self)
        guard !suffix.isEmpty else { return value }
        while value.hasSuffix(suffix) { value.removeLast(suffix.count) }
        return value
    }
}
