import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("Morax One PKCE")
struct MoraxOnePKCETests {
    @Test("S256 challenge matches the RFC 7636 appendix B vector")
    func challengeMatchesRFCVector() {
        let challenge = MoraxOnePKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test("verifier is 43 unreserved characters and new every time")
    func verifierIsWellFormedAndFresh() {
        let first = MoraxOnePKCE.makeVerifier()
        let second = MoraxOnePKCE.makeVerifier()
        #expect(first.count == 43)
        #expect(MoraxOnePKCE.isValidVerifier(first))
        #expect(first != second)
    }

    @Test("state is url-safe and new every time")
    func stateIsURLSafeAndFresh() {
        let state = MoraxOnePKCE.makeState()
        #expect(state.count >= 22)
        #expect(!state.contains("+") && !state.contains("/") && !state.contains("="))
        #expect(state != MoraxOnePKCE.makeState())
    }

    @Test("verifier validation refuses short values and reserved characters", arguments: [
        "short", String(repeating: "a", count: 129), String(repeating: "a", count: 42) + "+"
    ])
    func verifierValidationRefusesBadValues(verifier: String) {
        #expect(!MoraxOnePKCE.isValidVerifier(verifier))
    }

    @Test("base64url round-trips without padding")
    func base64URLRoundTrips() {
        let data = Data([0xFB, 0xFF, 0xBF, 0x00, 0x01])
        let encoded = MoraxOnePKCE.base64URLEncoded(data)
        #expect(!encoded.contains("="))
        #expect(MoraxOnePKCE.base64URLDecoded(encoded) == data)
    }
}

@Suite("Morax One configuration")
struct MoraxOneConfigurationTests {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "MoraxOneConfigurationTests-\(UUID().uuidString)")!
    }

    @Test("no client id leaves the link hidden")
    func missingClientIDHidesTheLink() {
        #expect(MoraxOneConfiguration.resolve(bundle: .main, defaults: makeDefaults()) == nil)
    }

    @Test("a client id in user defaults enables the link, trimmed")
    func userDefaultsClientIDEnablesTheLink() {
        let defaults = makeDefaults()
        defaults.set("  abc-123_x.y  ", forKey: MoraxOneConfiguration.defaultsKey)
        let configuration = MoraxOneConfiguration.resolve(bundle: .main, defaults: defaults)
        #expect(configuration?.clientID == "abc-123_x.y")
        #expect(configuration?.signalsEndpoint.absoluteString == "https://morax.one/api/signals/self")
    }

    @Test("a client id with unsafe characters is refused", arguments: ["a b", "id&x=1", "   "])
    func unsafeClientIDIsRefused(value: String) {
        let defaults = makeDefaults()
        defaults.set(value, forKey: MoraxOneConfiguration.defaultsKey)
        #expect(MoraxOneConfiguration.resolve(bundle: .main, defaults: defaults) == nil)
    }
}

@Suite("Morax One OAuth")
struct MoraxOneOAuthTests {
    private let server = MoraxOneAuthorizationServer(
        issuer: "https://auth.test/auth/v1",
        authorizationEndpoint: URL(string: "https://auth.test/auth/v1/oauth/authorize")!,
        tokenEndpoint: URL(string: "https://auth.test/auth/v1/oauth/token")!,
        codeChallengeMethodsSupported: ["S256"]
    )
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeClient(_ fake: FakeMoraxOneTransport) -> MoraxOneOAuthClient {
        let now = self.now
        return MoraxOneOAuthClient(configuration: MoraxOneFixtures.configuration, transport: fake.transport, now: { now })
    }

    @Test("discovery tries the RFC 8414 location first, then the issuer-relative ones")
    func discoveryURLsFollowRFC8414() {
        let urls = MoraxOneAuthorizationServer.discoveryURLs(for: MoraxOneConfiguration.defaultIssuer)
        #expect(urls.map(\.absoluteString) == [
            "https://jxlxkoylujctiipekflz.supabase.co/.well-known/oauth-authorization-server/auth/v1",
            "https://jxlxkoylujctiipekflz.supabase.co/auth/v1/.well-known/oauth-authorization-server",
            "https://jxlxkoylujctiipekflz.supabase.co/auth/v1/.well-known/openid-configuration"
        ])
    }

    @Test("metadata is accepted only for the same issuer, https endpoints on its host and S256")
    func metadataValidation() {
        let issuer = MoraxOneFixtures.issuer
        #expect(server.isValid(for: issuer))
        let otherIssuer = MoraxOneAuthorizationServer(issuer: "https://evil.test/auth/v1", authorizationEndpoint: server.authorizationEndpoint,
                                                      tokenEndpoint: server.tokenEndpoint, codeChallengeMethodsSupported: nil)
        let plainHTTP = MoraxOneAuthorizationServer(issuer: server.issuer, authorizationEndpoint: server.authorizationEndpoint,
                                                    tokenEndpoint: URL(string: "http://auth.test/auth/v1/oauth/token")!, codeChallengeMethodsSupported: nil)
        let otherHost = MoraxOneAuthorizationServer(issuer: server.issuer, authorizationEndpoint: URL(string: "https://evil.test/authorize")!,
                                                    tokenEndpoint: server.tokenEndpoint, codeChallengeMethodsSupported: nil)
        let plainOnly = MoraxOneAuthorizationServer(issuer: server.issuer, authorizationEndpoint: server.authorizationEndpoint,
                                                    tokenEndpoint: server.tokenEndpoint, codeChallengeMethodsSupported: ["plain"])
        #expect(!otherIssuer.isValid(for: issuer))
        #expect(!plainHTTP.isValid(for: issuer))
        #expect(!otherHost.isValid(for: issuer))
        #expect(!plainOnly.isValid(for: issuer))
    }

    @Test("discover falls back to the next location and rejects all-failing servers")
    func discoverFallsBack() async throws {
        let fake = FakeMoraxOneTransport()
        fake.reply("/auth/v1/.well-known/oauth-authorization-server", status: 200, json: MoraxOneFixtures.metadataJSON)
        let discovered = try await makeClient(fake).discover()
        #expect(discovered == server)
        #expect(fake.requests(to: FakeMoraxOneTransport.discoveryPath).count == 1)

        await #expect(throws: MoraxOneAuthorizationError.unreachable) {
            _ = try await makeClient(FakeMoraxOneTransport()).discover()
        }
    }

    @Test("authorization URL carries the public client, redirect, scopes, state and S256 challenge")
    func authorizationURLParameters() throws {
        let url = try #require(makeClient(FakeMoraxOneTransport()).authorizationURL(server: server, challenge: "challenge", state: "state-1"))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        #expect(url.absoluteString.hasPrefix("https://auth.test/auth/v1/oauth/authorize?"))
        #expect(query == [
            "response_type": "code",
            "client_id": "garage-client-id",
            "redirect_uri": "moraxgarage://oauth/callback",
            "scope": "openid email",
            "state": "state-1",
            "code_challenge": "challenge",
            "code_challenge_method": "S256"
        ])
    }

    @Test("callback yields the code only for the expected redirect and state")
    func callbackParsing() throws {
        let code = try MoraxOneOAuthClient.authorizationCode(
            from: URL(string: "moraxgarage://oauth/callback?code=abc&state=s1")!, expectedState: "s1")
        #expect(code == "abc")
        #expect(throws: MoraxOneAuthorizationError.stateMismatch) {
            try MoraxOneOAuthClient.authorizationCode(from: URL(string: "moraxgarage://oauth/callback?code=abc&state=other")!, expectedState: "s1")
        }
        #expect(throws: MoraxOneAuthorizationError.denied("access_denied")) {
            try MoraxOneOAuthClient.authorizationCode(from: URL(string: "moraxgarage://oauth/callback?error=access_denied&state=s1")!, expectedState: "s1")
        }
        #expect(throws: MoraxOneAuthorizationError.unexpectedCallback) {
            try MoraxOneOAuthClient.authorizationCode(from: URL(string: "moraxgame://oauth/callback?code=abc&state=s1")!, expectedState: "s1")
        }
        #expect(throws: MoraxOneAuthorizationError.missingCode) {
            try MoraxOneOAuthClient.authorizationCode(from: URL(string: "moraxgarage://oauth/callback?state=s1")!, expectedState: "s1")
        }
    }

    @Test("code exchange posts the verifier without any secret and reads the session")
    func codeExchange() async throws {
        let fake = FakeMoraxOneTransport()
        let idToken = MoraxOneFixtures.jwt(claims: ["email": "etienne@example.com"])
        fake.reply(FakeMoraxOneTransport.tokenPath, status: 200,
                   json: MoraxOneFixtures.tokenJSON(access: "access-1", refresh: "refresh-1", expiresIn: 3_600, idToken: idToken))

        let outcome = await makeClient(fake).exchange(code: "code-1", verifier: "verifier-1", server: server)

        #expect(outcome == .session(MoraxOneSession(accessToken: "access-1", refreshToken: "refresh-1",
                                                    expiresAt: now.addingTimeInterval(3_600), email: "etienne@example.com")))
        let request = try #require(fake.requests(to: FakeMoraxOneTransport.tokenPath).first)
        #expect(request.httpMethod == "POST")
        #expect(MoraxOneFixtures.formFields(in: request) == [
            "grant_type": "authorization_code",
            "code": "code-1",
            "redirect_uri": "moraxgarage://oauth/callback",
            "client_id": "garage-client-id",
            "code_verifier": "verifier-1"
        ])
    }

    @Test("refresh keeps a rotated refresh token, or the previous one when none comes back")
    func refreshRotation() async throws {
        let fake = FakeMoraxOneTransport()
        fake.reply(FakeMoraxOneTransport.tokenPath, status: 200, json: MoraxOneFixtures.tokenJSON(access: "access-2", refresh: "refresh-2"))
        fake.reply(FakeMoraxOneTransport.tokenPath, status: 200, json: MoraxOneFixtures.tokenJSON(access: "access-3", refresh: nil))
        let client = makeClient(fake)

        guard case .session(let rotated) = await client.refresh("refresh-1", server: server) else {
            Issue.record("expected a session")
            return
        }
        guard case .session(let kept) = await client.refresh("refresh-2", server: server) else {
            Issue.record("expected a session")
            return
        }
        #expect(rotated.refreshToken == "refresh-2")
        #expect(kept.refreshToken == "refresh-2")
        #expect(MoraxOneFixtures.formFields(in: fake.requests(to: FakeMoraxOneTransport.tokenPath)[0])["grant_type"] == "refresh_token")
    }

    @Test("only an OAuth refusal (400, 401) ends the session; proxies, 429 and 5xx are worth retrying",
          arguments: [(400, MoraxOneTokenOutcome.refused), (401, .refused), (403, .unreachable), (404, .unreachable),
                       (429, .unreachable), (503, .unreachable)])
    func refreshFailures(status: Int, expected: MoraxOneTokenOutcome) async {
        let fake = FakeMoraxOneTransport()
        fake.reply(FakeMoraxOneTransport.tokenPath, status: status, json: #"{"error":"invalid_grant"}"#)
        #expect(await makeClient(fake).refresh("refresh-1", server: server) == expected)
    }

    @Test("an unreachable token endpoint is not a refusal")
    func refreshNetworkFailure() async {
        let fake = FakeMoraxOneTransport()
        fake.failOnce(FakeMoraxOneTransport.tokenPath)
        #expect(await makeClient(fake).refresh("refresh-1", server: server) == .unreachable)
    }

    @Test("session reads expiry and email from the access token when the response omits them")
    func sessionFallsBackToAccessTokenClaims() {
        let access = MoraxOneFixtures.jwt(claims: ["exp": 1_800_000_900, "email": "user@example.com"])
        let session = MoraxOneSession(tokens: TokenResponse(accessToken: access, refreshToken: nil, expiresIn: nil, idToken: nil), receivedAt: now)
        #expect(session.expiresAt == Date(timeIntervalSince1970: 1_800_000_900))
        #expect(session.email == "user@example.com")
        #expect(session.needsRefresh(at: Date(timeIntervalSince1970: 1_800_000_800)))
        #expect(!session.needsRefresh(at: now))
    }
}

/// Answers `redirect.test` with a 307 to `elsewhere.test`, and counts any request that reaches it.
private final class RedirectingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var elsewhereHits = 0

    static var hitsElsewhere: Int { lock.withLock { elsewhereHits } }

    override class func canInit(with request: URLRequest) -> Bool {
        ["redirect.test", "elsewhere.test"].contains(request.url?.host ?? "")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.host == "elsewhere.test" {
            Self.lock.withLock { Self.elsewhereHits += 1 }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let target = URL(string: "https://elsewhere.test/oauth/token")!
        let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Morax One transport")
struct MoraxOneTransportTests {
    @Test("a redirect is returned as is, never followed with the code or the token")
    func redirectsAreNotFollowed() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingURLProtocol.self]
        let transport = MoraxOneHTTP.urlSessionTransport(base: configuration)
        var request = URLRequest(url: URL(string: "https://redirect.test/auth/v1/oauth/token")!)
        request.httpMethod = "POST"
        request.httpBody = Data("code=secret".utf8)

        let (_, response) = try await transport(request)

        #expect(response.statusCode == 307)
        #expect(RedirectingURLProtocol.hitsElsewhere == 0)
    }
}
