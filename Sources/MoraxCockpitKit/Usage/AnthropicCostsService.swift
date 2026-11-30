import Foundation
import Observation

/// Month-to-date Anthropic API spend as billed by Anthropic
/// (`GET /v1/organizations/cost_report`, Admin API).
///
/// For API customers only: it needs an Admin API key (`sk-ant-admin…`) of a Console
/// organisation and reports API usage, not a Claude Pro/Max subscription (Claude
/// subscription limits come from the Claude Code status line instead). The Admin API
/// is not available to individual Console accounts nor to the claude.ai Team plan.
@MainActor
@Observable
public final class AnthropicCostsService: TelemetryFeedControlling {
    public static let shared = AnthropicCostsService()
    public static let pollingInterval: TimeInterval = 300
    public static let requestTimeout: TimeInterval = 15
    public static let maximumPages = 10
    /// Daily buckets per page; the API allows at most 31.
    static let bucketsPerPage = 31
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/organizations/cost_report")!
    static let apiVersion = "2023-06-01"

    public private(set) var spend: PaidApiSpend?
    public private(set) var lastError: String?
    public private(set) var isRunning = false

    private let session: URLSession
    private let clock: () -> Date
    private var keyProvider: @Sendable () -> String? = { MoraxDefaults.canReadSecrets ? AnthropicAdminCredentials.read() : nil }
    private var pollingTask: Task<Void, Never>?
    /// Local time of the last successful fetch in this process (drives the restart freshness gate).
    private var lastSuccessAt: Date?

    public init(session: URLSession? = nil, now: @escaping () -> Date = Date.init) {
        self.clock = now
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    public func configure(keyProvider: @escaping @Sendable () -> String?) {
        self.keyProvider = keyProvider
    }

    private func loadKey() async -> String {
        let provider = keyProvider
        return await Task.detached(priority: .userInitiated) { provider() ?? "" }.value
    }

    // MARK: - TelemetryFeedControlling

    public func startMonitoring() {
        guard pollingTask == nil else { return }
        isRunning = true
        let firstDelay = FeedFreshness.initialDelay(lastSuccessAt: lastSuccessAt, now: clock(), interval: Self.pollingInterval)
        pollingTask = Task { [weak self] in
            // Checked off the main actor: a Keychain prompt must not freeze the UI.
            guard let key = await self?.loadKey(), !Task.isCancelled else { return }
            guard !key.isEmpty else {
                self?.stopMonitoring()
                return
            }
            if firstDelay > 0 { try? await Task.sleep(for: .seconds(firstDelay)) }
            if !Task.isCancelled { await self?.refresh() }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.pollingInterval))
                if !Task.isCancelled { await self?.refresh() }
            }
        }
    }

    public func stopMonitoring() {
        pollingTask?.cancel()
        pollingTask = nil
        isRunning = false
    }

    /// Fetches the billed total since the first day of the current UTC month.
    public func refresh() async {
        let key = await loadKey()
        guard !key.isEmpty else {
            spend = nil
            lastError = nil
            return
        }
        let now = clock()
        let since = OpenAICostsService.monthStartUTC(for: now)
        do {
            let total = try await fetchTotal(key: key, since: since)
            spend = Self.makeSpend(total: total, since: since, observedAt: now)
            lastError = nil
            lastSuccessAt = now
        } catch {
            // Keep the last good figure: a transient failure must not reset it to $0.
            lastError = (error as? CostsError)?.description ?? error.localizedDescription
            TelemetryLogger.lifecycle.error("Anthropic costs fetch failed: \(self.lastError ?? "", privacy: .public)")
        }
    }

    private func fetchTotal(key: String, since: Date) async throws -> Double {
        var url = Self.requestURL(since: since, page: nil)
        var totalCents = 0.0
        for _ in 0..<Self.maximumPages {
            var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200 else { throw CostsError.httpStatus(status) }
            let page = try Self.parsePage(data)
            totalCents += page.totalCents
            guard let next = page.nextPage else { break }
            url = Self.requestURL(since: since, page: next)
        }
        return (totalCents / 100 * 10_000).rounded() / 10_000
    }

    // MARK: - Pure helpers (tested)

    struct CostsPage: Equatable {
        /// Sum of `amount`, which the API reports in cents as a decimal string.
        let totalCents: Double
        let nextPage: String?
    }

    static func parsePage(_ data: Data) throws -> CostsPage {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buckets = root["data"] as? [[String: Any]] else {
            throw CostsError.unparseable
        }
        var total = 0.0
        for bucket in buckets {
            for result in bucket["results"] as? [[String: Any]] ?? [] {
                if let currency = result["currency"] as? String, currency.uppercased() != "USD" { continue }
                total += amount(result["amount"])
            }
        }
        let hasMore = (root["has_more"] as? Bool) ?? false
        let next = root["next_page"] as? String
        return CostsPage(totalCents: total, nextPage: hasMore ? next : nil)
    }

    /// `amount` is documented as a decimal string; a number is accepted too.
    private static func amount(_ value: Any?) -> Double {
        if let text = value as? String { return Double(text) ?? 0 }
        return (value as? NSNumber)?.doubleValue ?? 0
    }

    static func requestURL(since: Date, page: String?) -> URL {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "starting_at", value: rfc3339(since)),
            URLQueryItem(name: "bucket_width", value: "1d"),
            URLQueryItem(name: "limit", value: String(bucketsPerPage)),
        ]
        if let page { items.append(URLQueryItem(name: "page", value: page)) }
        components.queryItems = items
        return components.url!
    }

    static func rfc3339(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    static func makeSpend(total: Double, since: Date, observedAt: Date) -> PaidApiSpend {
        PaidApiSpend(
            provider: "anthropic",
            label: "Anthropic API",
            costUsd: total,
            calls: 0,
            totalTokens: 0,
            since: since,
            latestAt: nil,
            balanceUsd: nil,
            balanceCurrency: "USD",
            balanceObservedAt: observedAt,
            balanceAvailable: nil,
            balanceSpendUsd: total,
            balanceSpendSince: since
        )
    }

    enum CostsError: Error, CustomStringConvertible {
        case httpStatus(Int)
        case unparseable

        var description: String {
            switch self {
            case .httpStatus(401), .httpStatus(403):
                return String(localized: "Clé refusée — une clé Admin API (sk-ant-admin…) d'une organisation est requise")
            case .httpStatus(let code):
                return String(localized: "API Anthropic indisponible (HTTP \(code))")
            case .unparseable:
                return String(localized: "Réponse Anthropic illisible")
            }
        }
    }
}

extension PaidApiSpend {
    /// An Anthropic API line (not a Claude subscription).
    public static func isAnthropicAPI(_ spend: PaidApiSpend) -> Bool {
        let text = (spend.provider + " " + spend.label).lowercased()
        return text.contains("anthropic")
    }
}

extension UsageQuotaSnapshot {
    /// Replaces any Anthropic API line of the cockpit feed with the billed figure.
    public func replacingAnthropicSpend(_ spend: PaidApiSpend?) -> UsageQuotaSnapshot {
        guard let spend else { return self }
        let others = paidApiMonthToDate.filter { !PaidApiSpend.isAnthropicAPI($0) }
        return UsageQuotaSnapshot(ok: ok, capturedAt: capturedAt, gauges: gauges, paidApiMonthToDate: others + [spend])
    }
}
