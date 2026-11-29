import AuthenticationServices
import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("Morax One service")
@MainActor
final class MoraxOneServiceTests {
    private typealias Fixtures = MoraxOneFixtures
    private let signalsPath = FakeMoraxOneTransport.signalsPath
    private let tokenPath = FakeMoraxOneTransport.tokenPath
    private let discoveryPath = FakeMoraxOneTransport.discoveryPath

    private let directory = MoraxOneFixtures.temporaryDirectory()
    private let defaults = UserDefaults(suiteName: "MoraxOneServiceTests-\(UUID().uuidString)")!
    private var outboxURL: URL { directory.appending(path: "outbox.json") }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Helpers

    /// The default sleeper ends at once without retrying, so a scheduled backoff stays observable.
    private func makeService(
        store: InMemoryMoraxOneSessionStore,
        fake: FakeMoraxOneTransport,
        configuration: MoraxOneConfiguration? = MoraxOneFixtures.configuration,
        sleep: @escaping MoraxOneService.Sleeper = { _ in throw CancellationError() }
    ) -> MoraxOneService {
        MoraxOneService(configuration: configuration, store: store, outboxFile: MoraxOneOutboxFile(url: outboxURL),
                        transport: fake.transport, defaults: defaults, sleep: sleep)
    }

    /// A linked service restored from the store, after its launch-time flush finished.
    private func connectedService(
        fake: FakeMoraxOneTransport,
        store: InMemoryMoraxOneSessionStore = InMemoryMoraxOneSessionStore(MoraxOneFixtures.session()),
        pending: [MoraxOneSignal] = []
    ) async -> MoraxOneService {
        if !pending.isEmpty { MoraxOneOutboxFile(url: outboxURL).save(MoraxOneSignalOutbox(signals: pending)) }
        let service = makeService(store: store, fake: fake)
        await service.start()
        await service.flush()
        return service
    }

    private func sentBatchSizes(_ fake: FakeMoraxOneTransport) -> [Int] {
        fake.requests(to: signalsPath).map { Fixtures.sentSignals(in: $0).count }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else {
                Issue.record("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private var outboxFileExists: Bool { FileManager.default.fileExists(atPath: outboxURL.path) }

    // MARK: - Availability

    @Test("without a client id nothing is shown, stored or sent")
    func unavailableDoesNothing() async {
        let fake = FakeMoraxOneTransport()
        let service = makeService(store: InMemoryMoraxOneSessionStore(Fixtures.session()), fake: fake, configuration: nil)

        await service.start()
        service.recordMaintenance(startedAt: Date(), completedAt: Date())
        await service.flush()

        #expect(service.state == .unavailable)
        #expect(!service.isAvailable)
        #expect(service.pendingCount == 0)
        #expect(fake.requests(to: signalsPath).isEmpty)
        #expect(!outboxFileExists)
    }

    @Test("while not linked a cleanup queues nothing and a leftover outbox is never sent")
    func disconnectedQueuesNothing() async {
        MoraxOneOutboxFile(url: outboxURL).save(MoraxOneSignalOutbox(signals: [Fixtures.signal(1)]))
        let fake = FakeMoraxOneTransport()
        let service = makeService(store: InMemoryMoraxOneSessionStore(), fake: fake)

        await service.start()
        service.recordMaintenance(startedAt: Date(), completedAt: Date())

        await service.flush()

        #expect(service.state == .disconnected)
        #expect(service.pendingCount == 0)
        #expect(fake.requests(to: signalsPath).isEmpty)
    }

    @Test("a new link starts from an empty outbox, whatever an earlier one left on disk")
    func newLinkStartsEmpty() async {
        MoraxOneOutboxFile(url: outboxURL).save(MoraxOneSignalOutbox(signals: [Fixtures.signal(1)]))
        let fake = FakeMoraxOneTransport()
        fake.reply(discoveryPath, status: 200, json: Fixtures.metadataJSON)
        fake.reply(tokenPath, status: 200, json: Fixtures.tokenJSON(access: "access-1", refresh: "refresh-1"))
        fake.always(signalsPath, status: 200)
        let service = makeService(store: InMemoryMoraxOneSessionStore(), fake: fake)
        await service.start()

        await service.connect { url in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "moraxgarage://oauth/callback?code=code-1&state=\(state)")!
        }
        await service.flush()

        #expect(service.isConnected)
        #expect(service.pendingCount == 0)
        #expect(!outboxFileExists)
        #expect(fake.requests(to: signalsPath).isEmpty)
    }

    // MARK: - Sending

    @Test("a cleanup while linked sends one maintenance fact with the user's token, and nothing else")
    func recordSendsMaintenance() async throws {
        let fake = FakeMoraxOneTransport()
        fake.always(signalsPath, status: 200, json: #"{"accepted":1,"duplicates":0}"#)
        let service = await connectedService(fake: fake)
        let startedAt = Date(timeIntervalSince1970: 1_792_500_000)

        service.recordMaintenance(startedAt: startedAt, completedAt: startedAt.addingTimeInterval(3))
        await service.flush()

        let request = try #require(fake.requests(to: signalsPath).first)
        #expect(request.httpMethod == "POST")
        #expect(request.url == Fixtures.configuration.signalsEndpoint)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-1")
        let bodyData = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(Array(body.keys) == ["signals"])
        let sent = try #require(Fixtures.sentSignals(in: request).first)
        let installID = try #require(defaults.string(forKey: MoraxOneService.installIDKey)).lowercased()
        #expect(sent["id"] as? String == "maint:\(installID):2026-10-20T12:40:00.000Z")
        #expect(sent["app"] as? String == "garage")
        #expect(sent["type"] as? String == "mac.maintained")
        #expect(sent["amount"] as? Int == 1)
        #expect(sent["at"] as? String == "2026-10-20T12:40:03.000Z")
        #expect(Set(sent.keys) == ["id", "app", "type", "amount", "at"])
        #expect(service.pendingCount == 0)
        #expect(!outboxFileExists)
    }

    @Test("more than 50 waiting signals leave in batches of at most 50")
    func batchesOfFifty() async {
        let fake = FakeMoraxOneTransport()
        fake.always(signalsPath, status: 200)
        let service = await connectedService(fake: fake, pending: (0..<120).map(Fixtures.signal))
        #expect(sentBatchSizes(fake) == [50, 50, 20])
        #expect(service.pendingCount == 0)
    }

    @Test("a 400 drops the batch and carries on")
    func badRequestDropsTheBatch() async {
        let fake = FakeMoraxOneTransport()
        fake.reply(signalsPath, status: 400)
        fake.always(signalsPath, status: 200)
        let service = await connectedService(fake: fake, pending: (0..<60).map(Fixtures.signal))
        #expect(sentBatchSizes(fake) == [50, 10])
        #expect(service.pendingCount == 0)
    }

    @Test("a 413 halves the batch instead of dropping signals")
    func tooLargeHalvesTheBatch() async {
        let fake = FakeMoraxOneTransport()
        fake.reply(signalsPath, status: 413)
        fake.always(signalsPath, status: 200)
        let service = await connectedService(fake: fake, pending: (0..<60).map(Fixtures.signal))
        #expect(sentBatchSizes(fake) == [50, 25, 25, 10])
        #expect(service.pendingCount == 0)
    }

    @Test("403 and 422 keep the signals and stop without retrying", arguments: [403, 422])
    func refusalKeepsSignals(status: Int) async {
        let fake = FakeMoraxOneTransport()
        fake.always(signalsPath, status: status)
        let service = await connectedService(fake: fake, pending: [Fixtures.signal(1), Fixtures.signal(2)])
        #expect(fake.requests(to: signalsPath).count == 1)
        #expect(service.pendingCount == 2)
        #expect(outboxFileExists)
        #expect(service.scheduledRetryDelay == nil)
        #expect(service.isConnected)
    }

    @Test("network errors, server errors and unexpected answers keep the signals and back off",
          arguments: [nil, 404, 500, 503] as [Int?])
    func failuresBackOff(status: Int?) async {
        let fake = FakeMoraxOneTransport()
        if let status { fake.always(signalsPath, status: status) }
        let service = await connectedService(fake: fake, pending: [Fixtures.signal(1)])
        #expect(service.pendingCount == 1)
        #expect(service.scheduledRetryDelay == MoraxOneService.initialRetryDelay)

        await service.flush()
        #expect(service.scheduledRetryDelay == MoraxOneService.initialRetryDelay * 2)
        #expect(service.pendingCount == 1)
    }

    @Test("after a backoff the retry delivers what waited")
    func retryDeliversAfterBackoff() async throws {
        let fake = FakeMoraxOneTransport()
        fake.reply(signalsPath, status: 503)
        fake.always(signalsPath, status: 200)
        MoraxOneOutboxFile(url: outboxURL).save(MoraxOneSignalOutbox(signals: [Fixtures.signal(1)]))
        let service = makeService(store: InMemoryMoraxOneSessionStore(Fixtures.session()), fake: fake, sleep: { _ in })

        await service.start()
        try await waitUntil { service.pendingCount == 0 }

        #expect(fake.requests(to: signalsPath).count == 2)
        #expect(service.scheduledRetryDelay == nil)
    }

    @Test("waiting signals survive a restart")
    func outboxSurvivesRestart() async {
        let store = InMemoryMoraxOneSessionStore(Fixtures.session())
        let offline = FakeMoraxOneTransport()
        let first = await connectedService(fake: offline, store: store)
        first.recordMaintenance(startedAt: Date(), completedAt: Date())
        await first.flush()
        #expect(first.pendingCount == 1)

        let online = FakeMoraxOneTransport()
        online.always(signalsPath, status: 200)
        let second = makeService(store: store, fake: online)
        await second.start()
        await second.flush()

        #expect(online.requests(to: signalsPath).count == 1)
        #expect(second.pendingCount == 0)
    }

    // MARK: - Session renewal

    @Test("a 401 renews the session once, keeps the rotated refresh token and resends")
    func unauthorizedRenewsOnce() async throws {
        let fake = FakeMoraxOneTransport()
        fake.reply(signalsPath, status: 401)
        fake.reply(signalsPath, status: 200)
        fake.reply(discoveryPath, status: 200, json: Fixtures.metadataJSON)
        fake.reply(tokenPath, status: 200, json: Fixtures.tokenJSON(access: "access-2", refresh: "refresh-2"))
        let store = InMemoryMoraxOneSessionStore(Fixtures.session())

        let service = await connectedService(fake: fake, store: store, pending: [Fixtures.signal(1)])

        #expect(fake.requests(to: signalsPath).map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer access-1", "Bearer access-2"])
        let refresh = try #require(fake.requests(to: tokenPath).first)
        #expect(Fixtures.formFields(in: refresh)["refresh_token"] == "refresh-1")
        #expect(store.session?.accessToken == "access-2")
        #expect(store.session?.refreshToken == "refresh-2")
        #expect(service.state == .connected(email: "etienne@example.com"))
        #expect(service.pendingCount == 0)
    }

    @Test("a second 401 after renewing keeps the signals and stops quietly")
    func repeatedUnauthorizedKeepsSignals() async {
        let fake = FakeMoraxOneTransport()
        fake.always(signalsPath, status: 401)
        fake.reply(discoveryPath, status: 200, json: Fixtures.metadataJSON)
        fake.reply(tokenPath, status: 200, json: Fixtures.tokenJSON(access: "access-2", refresh: "refresh-2"))

        let service = await connectedService(fake: fake, pending: [Fixtures.signal(1)])

        #expect(fake.requests(to: signalsPath).count == 2)
        #expect(fake.requests(to: tokenPath).count == 1)
        #expect(service.pendingCount == 1)
        #expect(service.isConnected)
        #expect(service.scheduledRetryDelay == nil)
    }

    @Test("a refused renewal disconnects quietly and forgets everything")
    func refusedRenewalDisconnects() async {
        let fake = FakeMoraxOneTransport()
        fake.always(signalsPath, status: 401)
        fake.reply(discoveryPath, status: 200, json: Fixtures.metadataJSON)
        fake.reply(tokenPath, status: 400, json: #"{"error":"invalid_grant"}"#)
        let store = InMemoryMoraxOneSessionStore(Fixtures.session())

        let service = await connectedService(fake: fake, store: store, pending: [Fixtures.signal(1)])

        #expect(service.state == .disconnected)
        #expect(service.connectionMessage == nil)
        #expect(store.session == nil)
        #expect(service.pendingCount == 0)
        #expect(!outboxFileExists)
    }

    @Test("an access token about to expire is renewed before sending")
    func expiringTokenIsRenewedFirst() async {
        let fake = FakeMoraxOneTransport()
        fake.always(signalsPath, status: 200)
        fake.reply(discoveryPath, status: 200, json: Fixtures.metadataJSON)
        fake.reply(tokenPath, status: 200, json: Fixtures.tokenJSON(access: "access-2", refresh: "refresh-2"))
        let store = InMemoryMoraxOneSessionStore(Fixtures.session(expiresAt: Date().addingTimeInterval(30)))

        _ = await connectedService(fake: fake, store: store, pending: [Fixtures.signal(1)])

        #expect(fake.requests(to: tokenPath).count == 1)
        #expect(fake.requests(to: signalsPath).map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer access-2"])
    }

    // MARK: - Connect and disconnect

    @Test("connecting runs PKCE S256 and keeps the session in the store")
    func connectStoresTheSession() async throws {
        let fake = FakeMoraxOneTransport()
        fake.reply(discoveryPath, status: 200, json: Fixtures.metadataJSON)
        let idToken = Fixtures.jwt(claims: ["email": "etienne@example.com"])
        fake.reply(tokenPath, status: 200, json: Fixtures.tokenJSON(access: "access-1", refresh: "refresh-1", idToken: idToken))
        let store = InMemoryMoraxOneSessionStore()
        let service = makeService(store: store, fake: fake)
        await service.start()

        var authorizationQuery: [String: String] = [:]
        await service.connect { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            authorizationQuery = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
            let state = authorizationQuery["state"] ?? ""
            return URL(string: "moraxgarage://oauth/callback?code=code-1&state=\(state)")!
        }

        #expect(service.state == .connected(email: "etienne@example.com"))
        #expect(service.connectionMessage == nil)
        #expect(store.session?.accessToken == "access-1")
        let exchange = try #require(fake.requests(to: tokenPath).first)
        let verifier = try #require(Fixtures.formFields(in: exchange)["code_verifier"])
        #expect(MoraxOnePKCE.isValidVerifier(verifier))
        #expect(authorizationQuery["code_challenge"] == MoraxOnePKCE.challenge(for: verifier))
        #expect(authorizationQuery["code_challenge_method"] == "S256")
        #expect(authorizationQuery["client_id"] == "garage-client-id")
    }

    @Test("a cancelled sign-in returns to disconnected without a message")
    func cancelledSignIn() async {
        let fake = FakeMoraxOneTransport()
        fake.reply(discoveryPath, status: 200, json: Fixtures.metadataJSON)
        let service = makeService(store: InMemoryMoraxOneSessionStore(), fake: fake)

        await service.connect { _ in throw ASWebAuthenticationSessionError(.canceledLogin) }

        #expect(service.state == .disconnected)
        #expect(service.connectionMessage == nil)
    }

    @Test("a redirect with a foreign state is refused and no code is exchanged")
    func foreignStateIsRefused() async {
        let fake = FakeMoraxOneTransport()
        fake.reply(discoveryPath, status: 200, json: Fixtures.metadataJSON)
        let service = makeService(store: InMemoryMoraxOneSessionStore(), fake: fake)

        await service.connect { _ in URL(string: "moraxgarage://oauth/callback?code=code-1&state=forged")! }

        #expect(service.state == .disconnected)
        #expect(service.connectionMessage == "La liaison avec Morax One n'a pas abouti.")
        #expect(fake.requests(to: tokenPath).isEmpty)
    }

    @Test("an unreachable Morax One leaves the link possible later")
    func unreachableSignIn() async {
        let service = makeService(store: InMemoryMoraxOneSessionStore(), fake: FakeMoraxOneTransport())
        var didOpenBrowser = false

        await service.connect { url in
            didOpenBrowser = true
            return url
        }

        #expect(!didOpenBrowser)
        #expect(service.state == .disconnected)
        #expect(service.connectionMessage == "Morax One ne répond pas pour l'instant. La liaison reste possible plus tard.")
    }

    @Test("Déconnecter forgets the session, the waiting signals and the keychain item")
    func disconnectClearsEverything() async {
        let fake = FakeMoraxOneTransport()
        fake.always(signalsPath, status: 503)
        let store = InMemoryMoraxOneSessionStore(Fixtures.session())
        let service = await connectedService(fake: fake, store: store, pending: [Fixtures.signal(1)])

        await service.disconnect()
        service.recordMaintenance(startedAt: Date(), completedAt: Date())

        #expect(service.state == .disconnected)
        #expect(service.pendingCount == 0)
        #expect(service.scheduledRetryDelay == nil)
        #expect(store.session == nil)
        #expect(!outboxFileExists)
    }

    @Test("HTTP answers map to the hub contract")
    func dispositionMapping() {
        #expect(MoraxOneService.disposition(forStatus: 200) == .delivered)
        #expect(MoraxOneService.disposition(forStatus: 400) == .rejected)
        #expect(MoraxOneService.disposition(forStatus: 401) == .unauthorized)
        #expect(MoraxOneService.disposition(forStatus: 403) == .refused)
        #expect(MoraxOneService.disposition(forStatus: 413) == .tooLarge)
        #expect(MoraxOneService.disposition(forStatus: 422) == .refused)
        #expect(MoraxOneService.disposition(forStatus: 429) == .retryLater)
        #expect(MoraxOneService.disposition(forStatus: 503) == .retryLater)
        #expect(MoraxOneService.disposition(forStatus: nil) == .retryLater)
    }
}
