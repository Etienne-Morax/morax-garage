import Foundation
@testable import MoraxCockpitKit

/// Scripted Morax One endpoints, matched by URL path. Replies queued for a path are used
/// first, then the path's standing reply; anything else fails like an unreachable host.
final class FakeMoraxOneTransport: @unchecked Sendable {
    static let discoveryPath = "/.well-known/oauth-authorization-server/auth/v1"
    static let tokenPath = "/auth/v1/oauth/token"
    static let signalsPath = "/api/signals/self"

    private enum Reply {
        case response(status: Int, body: Data)
        case failure
    }

    private let lock = NSLock()
    private var queued: [String: [Reply]] = [:]
    private var standing: [String: Reply] = [:]
    private var recorded: [URLRequest] = []

    func reply(_ path: String, status: Int, json: String = "{}") {
        lock.withLock { queued[path, default: []].append(.response(status: status, body: Data(json.utf8))) }
    }

    func failOnce(_ path: String) {
        lock.withLock { queued[path, default: []].append(.failure) }
    }

    func always(_ path: String, status: Int, json: String = "{}") {
        lock.withLock { standing[path] = .response(status: status, body: Data(json.utf8)) }
    }

    func requests(to path: String) -> [URLRequest] {
        lock.withLock { recorded.filter { $0.url?.path == path } }
    }

    var transport: MoraxOneTransport {
        { [self] request in try self.handle(request) }
    }

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let reply: Reply? = lock.withLock {
            recorded.append(request)
            let path = request.url?.path ?? ""
            if var list = queued[path], !list.isEmpty {
                let next = list.removeFirst()
                queued[path] = list
                return next
            }
            return standing[path]
        }
        guard case .response(let status, let body)? = reply, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
            throw URLError(.cannotConnectToHost)
        }
        return (body, response)
    }
}

final class InMemoryMoraxOneSessionStore: MoraxOneSessionStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: MoraxOneSession?

    init(_ session: MoraxOneSession? = nil) {
        stored = session
    }

    var session: MoraxOneSession? { lock.withLock { stored } }

    func load() -> MoraxOneSession? { lock.withLock { stored } }

    @discardableResult
    func save(_ session: MoraxOneSession) -> Bool {
        lock.withLock { stored = session }
        return true
    }

    @discardableResult
    func clear() -> Bool {
        lock.withLock { stored = nil }
        return true
    }
}

enum MoraxOneFixtures {
    static let issuer = URL(string: "https://auth.test/auth/v1")!
    static let configuration = MoraxOneConfiguration(
        clientID: "garage-client-id",
        issuer: issuer,
        signalsEndpoint: URL(string: "https://hub.test/api/signals/self")!
    )

    static let metadataJSON = """
    {"issuer":"https://auth.test/auth/v1",
     "authorization_endpoint":"https://auth.test/auth/v1/oauth/authorize",
     "token_endpoint":"https://auth.test/auth/v1/oauth/token",
     "code_challenge_methods_supported":["S256"]}
    """

    static func tokenJSON(access: String, refresh: String?, expiresIn: Int = 3_600, idToken: String? = nil) -> String {
        var fields = ["\"access_token\":\"\(access)\"", "\"token_type\":\"bearer\"", "\"expires_in\":\(expiresIn)"]
        if let refresh { fields.append("\"refresh_token\":\"\(refresh)\"") }
        if let idToken { fields.append("\"id_token\":\"\(idToken)\"") }
        return "{\(fields.joined(separator: ","))}"
    }

    /// An unsigned JWT carrying the given claims (the app never checks signatures).
    static func jwt(claims: [String: Any]) -> String {
        let header = MoraxOnePKCE.base64URLEncoded(Data(#"{"alg":"none"}"#.utf8))
        let payload = MoraxOnePKCE.base64URLEncoded((try? JSONSerialization.data(withJSONObject: claims)) ?? Data())
        return "\(header).\(payload).signature"
    }

    static func session(access: String = "access-1", refresh: String? = "refresh-1",
                        expiresAt: Date? = Date().addingTimeInterval(3_600), email: String? = "etienne@example.com") -> MoraxOneSession {
        MoraxOneSession(accessToken: access, refreshToken: refresh, expiresAt: expiresAt, email: email)
    }

    static func signal(_ index: Int) -> MoraxOneSignal {
        MoraxOneSignal(id: "maint:test:\(index)", app: "garage", type: "mac.maintained", amount: 1,
                       at: "2026-10-20T10:00:00.000Z")
    }

    static func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "MoraxOneTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Decodes the `signals` array of a recorded request body.
    static func sentSignals(in request: URLRequest) -> [[String: Any]] {
        guard let body = request.httpBody,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [] }
        return object["signals"] as? [[String: Any]] ?? []
    }

    static func formFields(in request: URLRequest) -> [String: String] {
        guard let body = request.httpBody, let text = String(data: body, encoding: .utf8) else { return [:] }
        var components = URLComponents()
        components.percentEncodedQuery = text
        return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
    }
}
