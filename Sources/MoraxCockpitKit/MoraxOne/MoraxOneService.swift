import AuthenticationServices
import Foundation
import Observation

/// Optional link between Garage and the user's Morax One account. Once linked, every
/// finished cleanup becomes one `mac.maintained` fact, queued on disk and sent to
/// `POST /api/signals/self` with the user's own OAuth token. Without a configured client
/// id the service stays `.unavailable`: no UI, no disk, no network.
@MainActor
@Observable
public final class MoraxOneService {
    public static let shared = MoraxOneService()

    public enum ConnectionState: Equatable, Sendable {
        case unavailable
        case disconnected
        case connecting
        case connected(email: String?)
    }

    /// Opens the authorization page and returns the redirect URL (ASWebAuthenticationSession).
    public typealias Authenticator = @MainActor (URL) async throws -> URL
    public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

    public static let initialRetryDelay: TimeInterval = 60
    public static let maximumRetryDelay: TimeInterval = 3_600
    static let installIDKey = "moraxOneInstallID"

    public private(set) var state: ConnectionState
    /// Calm, user-facing note about the last connection attempt, `nil` when there is nothing to say.
    public private(set) var connectionMessage: String?
    public private(set) var pendingCount = 0
    /// Delay of the retry waiting after a network or server failure, `nil` when none is pending.
    public private(set) var scheduledRetryDelay: TimeInterval?

    public let configuration: MoraxOneConfiguration?
    @ObservationIgnored private let oauthClient: MoraxOneOAuthClient?
    @ObservationIgnored private let vault: MoraxOneSessionVault
    @ObservationIgnored private let outboxFile: MoraxOneOutboxFile
    @ObservationIgnored private let transport: MoraxOneTransport
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: Sleeper

    @ObservationIgnored private var session: MoraxOneSession?
    @ObservationIgnored private var outbox = MoraxOneSignalOutbox()
    @ObservationIgnored private var server: MoraxOneAuthorizationServer?
    @ObservationIgnored private var hasStarted = false
    /// Bumped by every connect and disconnect: a reply arriving after either is ignored.
    @ObservationIgnored private var sessionGeneration = 0
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var flushSerial = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var failureCount = 0

    public init(
        configuration: MoraxOneConfiguration? = MoraxOneConfiguration.resolve(),
        store: any MoraxOneSessionStoring = KeychainMoraxOneSessionStore(),
        outboxFile: MoraxOneOutboxFile = MoraxOneOutboxFile(),
        transport: @escaping MoraxOneTransport = MoraxOneHTTP.urlSessionTransport(),
        defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping Sleeper = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.configuration = configuration
        self.oauthClient = configuration.map { MoraxOneOAuthClient(configuration: $0, transport: transport, now: now) }
        self.vault = MoraxOneSessionVault(store: store)
        self.outboxFile = outboxFile
        self.transport = transport
        self.defaults = defaults
        self.now = now
        self.sleep = sleep
        self.state = configuration == nil ? .unavailable : .disconnected
    }

    public var isAvailable: Bool { configuration != nil }

    public var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    // MARK: - Lifecycle

    /// Restores the session and the waiting signals, then sends them. No request when nothing waits.
    public func start() async {
        guard isAvailable, !hasStarted else { return }
        hasStarted = true
        let generation = sessionGeneration
        let stored = await vault.load()
        // No session (or an unreadable keychain): leave any outbox file alone. It is never
        // sent without a session, and a new link starts from an empty outbox anyway.
        guard generation == sessionGeneration, let stored else { return }
        session = stored
        state = .connected(email: stored.email)
        outbox = outboxFile.load()
        pendingCount = outbox.count
        if !outbox.isEmpty { requestFlush() }
    }

    public func connect(using authenticate: Authenticator) async {
        guard let oauthClient, state == .disconnected else { return }
        sessionGeneration += 1
        let generation = sessionGeneration
        state = .connecting
        connectionMessage = nil
        do {
            let server = try await authorizationServer(oauthClient)
            let verifier = MoraxOnePKCE.makeVerifier()
            let expectedState = MoraxOnePKCE.makeState()
            let challenge = MoraxOnePKCE.challenge(for: verifier)
            guard let url = oauthClient.authorizationURL(server: server, challenge: challenge, state: expectedState) else {
                throw MoraxOneAuthorizationError.unreachable
            }
            let callback = try await authenticate(url)
            let code = try MoraxOneOAuthClient.authorizationCode(from: callback, expectedState: expectedState)
            let outcome = await oauthClient.exchange(code: code, verifier: verifier, server: server)
            guard generation == sessionGeneration else { return }
            try await finishConnecting(with: outcome, generation: generation)
        } catch {
            guard generation == sessionGeneration else { return }
            state = .disconnected
            connectionMessage = Self.message(for: error)
        }
    }

    /// Forgets the session, the waiting signals and the keychain item. Also the quiet path
    /// taken when Morax One refuses to renew the session.
    public func disconnect() async {
        guard isAvailable else { return }
        sessionGeneration += 1
        flushTask?.cancel()
        flushTask = nil
        cancelRetry()
        session = nil
        replaceOutbox(MoraxOneSignalOutbox())
        state = .disconnected
        connectionMessage = nil
        await vault.clear()
    }

    // MARK: - Signals

    /// Queues one maintenance for a cleanup that moved items to the Trash. Ignored unless linked.
    public func recordMaintenance(startedAt: Date, completedAt: Date) {
        guard isConnected, session != nil else { return }
        let signal = MoraxOneSignal.maintenance(installID: installID(), startedAt: startedAt, completedAt: completedAt)
        replaceOutbox(outbox.enqueuing(signal))
        requestFlush()
    }

    /// Sends what waits; joins the pass already running instead of starting a second one.
    public func flush() async {
        await requestFlush().value
    }

    @discardableResult
    private func requestFlush() -> Task<Void, Never> {
        if let flushTask { return flushTask }
        flushSerial += 1
        let serial = flushSerial
        let task = Task { [weak self] in
            await self?.drainOutbox()
            guard let self, self.flushSerial == serial else { return }
            self.flushTask = nil
        }
        flushTask = task
        return task
    }

    private func drainOutbox() async {
        let generation = sessionGeneration
        var batchLimit = MoraxOneSignalOutbox.maximumBatchSize
        var hasRetriedUnauthorized = false
        while generation == sessionGeneration {
            let batch = outbox.nextBatch(limit: batchLimit)
            guard !batch.isEmpty else {
                cancelRetry()
                return
            }
            guard let token = await accessToken(forceRefresh: false, generation: generation) else { return }
            let status = await post(batch, token: token)
            guard generation == sessionGeneration else { return }
            switch Self.disposition(forStatus: status) {
            case .delivered:
                replaceOutbox(outbox.removing(batch))
                failureCount = 0
                hasRetriedUnauthorized = false
            case .rejected:
                TelemetryLogger.moraxOne.error("Morax One rejected \(batch.count, privacy: .public) signal(s) (HTTP 400); dropped")
                replaceOutbox(outbox.removing(batch))
                hasRetriedUnauthorized = false
            case .unauthorized:
                guard !hasRetriedUnauthorized else {
                    TelemetryLogger.moraxOne.notice("Morax One still answers 401 after a refresh; signals kept")
                    return
                }
                hasRetriedUnauthorized = true
                guard await accessToken(forceRefresh: true, generation: generation) != nil else { return }
            case .tooLarge where batch.count > 1:
                batchLimit = max(1, batch.count / 2)
            case .tooLarge:
                TelemetryLogger.moraxOne.error("Morax One refused a single signal as too large (HTTP 413); dropped")
                replaceOutbox(outbox.removing(batch))
            case .refused:
                TelemetryLogger.moraxOne.notice("Morax One refused the signals (HTTP \(status ?? 0, privacy: .public)); kept")
                return
            case .retryLater:
                scheduleRetry()
                return
            }
        }
    }

    enum Disposition: Equatable {
        case delivered, rejected, unauthorized, tooLarge, refused, retryLater
    }

    /// 200 counts duplicates as delivered; 403/422 keep the signals until something changes;
    /// network failures, 5xx and anything unexpected (a 404 before the route ships) wait and retry.
    static func disposition(forStatus status: Int?) -> Disposition {
        switch status {
        case .some(200...299): return .delivered
        case 400: return .rejected
        case 401: return .unauthorized
        case 403, 422: return .refused
        case 413: return .tooLarge
        default: return .retryLater
        }
    }

    private func post(_ batch: [MoraxOneSignal], token: String) async -> Int? {
        guard let configuration else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let body = try? encoder.encode(SignalBatch(signals: batch)) else { return nil }
        var request = URLRequest(url: configuration.signalsEndpoint, timeoutInterval: MoraxOneHTTP.requestTimeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        guard let (_, response) = try? await transport(request) else { return nil }
        return response.statusCode
    }

    private struct SignalBatch: Encodable {
        let signals: [MoraxOneSignal]
    }

    // MARK: - Session

    private func finishConnecting(with outcome: MoraxOneTokenOutcome, generation: Int) async throws {
        switch outcome {
        case .session(let newSession):
            let isSaved = await vault.save(newSession)
            guard generation == sessionGeneration else { return }
            // A new link starts with an empty outbox: nothing queued earlier may reach this account.
            hasStarted = true
            replaceOutbox(MoraxOneSignalOutbox())
            session = newSession
            state = .connected(email: newSession.email)
            if !isSaved {
                TelemetryLogger.moraxOne.error("Morax One session could not be saved to the keychain")
                connectionMessage = String(localized: "Le trousseau n'a pas gardé la session : la liaison durera jusqu'à la fermeture de Garage.")
            }
        case .refused:
            throw MoraxOneAuthorizationError.exchangeRefused
        case .unreachable:
            throw MoraxOneAuthorizationError.unreachable
        }
    }

    /// A valid access token, renewed first when it is about to expire (or after a 401).
    /// `nil` means stop this pass: either a retry is scheduled or the session has ended.
    private func accessToken(forceRefresh: Bool, generation: Int) async -> String? {
        guard let current = session else { return nil }
        guard forceRefresh || current.needsRefresh(at: now()) else { return current.accessToken }
        guard let refreshToken = current.refreshToken, let oauthClient else {
            await disconnect()
            return nil
        }
        guard let server = try? await authorizationServer(oauthClient) else {
            scheduleRetry()
            return nil
        }
        let outcome = await oauthClient.refresh(refreshToken, server: server)
        guard generation == sessionGeneration else { return nil }
        switch outcome {
        case .session(let renewed):
            let kept = MoraxOneSession(
                accessToken: renewed.accessToken,
                refreshToken: renewed.refreshToken,
                expiresAt: renewed.expiresAt,
                email: renewed.email ?? current.email
            )
            session = kept
            state = .connected(email: kept.email)
            await vault.save(kept)
            return generation == sessionGeneration ? kept.accessToken : nil
        case .refused:
            TelemetryLogger.moraxOne.notice("Morax One refused to renew the session; disconnected")
            await disconnect()
            return nil
        case .unreachable:
            scheduleRetry()
            return nil
        }
    }

    private func authorizationServer(_ client: MoraxOneOAuthClient) async throws -> MoraxOneAuthorizationServer {
        if let server { return server }
        let discovered = try await client.discover()
        server = discovered
        return discovered
    }

    // MARK: - Helpers

    private func replaceOutbox(_ newOutbox: MoraxOneSignalOutbox) {
        outbox = newOutbox
        pendingCount = newOutbox.count
        outboxFile.save(newOutbox)
    }

    private func scheduleRetry() {
        failureCount += 1
        let delay = min(Self.maximumRetryDelay, Self.initialRetryDelay * pow(2, Double(failureCount - 1)))
        scheduledRetryDelay = delay
        retryTask?.cancel()
        let sleep = self.sleep
        retryTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            self.scheduledRetryDelay = nil
            await self.flush()
        }
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
        scheduledRetryDelay = nil
        failureCount = 0
    }

    /// A random id created once per install, so two Macs never share a maintenance id.
    private func installID() -> UUID {
        if let raw = defaults.string(forKey: Self.installIDKey), let id = UUID(uuidString: raw) { return id }
        let id = UUID()
        defaults.set(id.uuidString, forKey: Self.installIDKey)
        return id
    }

    static func message(for error: Error) -> String? {
        if error is CancellationError { return nil }
        if let webError = error as? ASWebAuthenticationSessionError, webError.code == .canceledLogin { return nil }
        switch error as? MoraxOneAuthorizationError {
        case .unreachable:
            return String(localized: "Morax One ne répond pas pour l'instant. La liaison reste possible plus tard.")
        case .denied:
            return String(localized: "Morax One n'a pas accordé l'accès à Garage.")
        default:
            return String(localized: "La liaison avec Morax One n'a pas abouti.")
        }
    }
}
