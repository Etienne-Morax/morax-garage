import Foundation
import Testing
@testable import MoraxCockpitKit

private final class AnthropicCostsURLProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var responses: [(Int, Data)] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let (status, data) = Self.responses.isEmpty ? (500, Data()) : Self.responses.removeFirst()
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func queue(_ items: [(Int, String)]) {
        lock.lock(); defer { lock.unlock() }
        responses = items.map { ($0.0, Data($0.1.utf8)) }
        requests = []
    }
}

@Suite("Anthropic costs service", .serialized)
@MainActor
struct AnthropicCostsServiceTests {
    // 2027-01-15T08:00:00Z, month opens 2027-01-01T00:00:00Z
    private let now = Date(timeIntervalSince1970: 1_798_761_600 + 8 * 3_600 + 14 * 86_400)

    /// `amounts` are in cents, as decimal strings, like the API sends them.
    private func page(_ amounts: [String], currency: String = "USD", next: String? = nil) -> String {
        let results = amounts.map { #"{"amount":"\#($0)","currency":"\#(currency)"}"# }.joined(separator: ",")
        let more = next.map { #""has_more":true,"next_page":"\#($0)""# } ?? #""has_more":false,"next_page":null"#
        return #"{"data":[{"starting_at":"2027-01-01T00:00:00Z","ending_at":"2027-01-02T00:00:00Z","results":[\#(results)]},{"starting_at":"2027-01-02T00:00:00Z","ending_at":"2027-01-03T00:00:00Z","results":[]}],\#(more)}"#
    }

    private func makeService(key: String? = "sk-ant-admin01-test") -> AnthropicCostsService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AnthropicCostsURLProtocol.self]
        let service = AnthropicCostsService(session: URLSession(configuration: configuration), now: { [now] in now })
        service.configure(keyProvider: { key })
        return service
    }

    @Test("sums cents across buckets and pages and reports dollars since the UTC month start")
    func sumsCentsAcrossPages() async {
        AnthropicCostsURLProtocol.queue([(200, page(["123.45", "76.55"], next: "page_2")), (200, page(["1000"]))])
        let service = makeService()

        await service.refresh()

        #expect(service.spend?.balanceSpendUsd == 12.0)
        #expect(service.spend?.provider == "anthropic")
        #expect(service.spend?.balanceSpendSince == Date(timeIntervalSince1970: 1_798_761_600))
        #expect(service.lastError == nil)
        let requests = AnthropicCostsURLProtocol.requests
        #expect(requests.count == 2)
        let first = requests[0].url?.absoluteString ?? ""
        #expect(first.hasPrefix("https://api.anthropic.com/v1/organizations/cost_report?"))
        #expect(first.contains("starting_at=2027-01-01T00:00:00Z") || first.contains("starting_at=2027-01-01T00%3A00%3A00Z"))
        #expect(first.contains("bucket_width=1d"))
        #expect(first.contains("limit=31"))
        #expect(requests[1].url?.absoluteString.contains("page=page_2") == true)
        #expect(requests[0].value(forHTTPHeaderField: "x-api-key") == "sk-ant-admin01-test")
        #expect(requests[0].value(forHTTPHeaderField: "anthropic-version") != nil)
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("ignores amounts in a currency other than USD")
    func ignoresOtherCurrencies() throws {
        let data = Data(page(["500"], currency: "EUR").utf8)

        #expect(try AnthropicCostsService.parsePage(data).totalCents == 0)
    }

    @Test("a refused key keeps the last good figure and names the Admin API key")
    func refusedKeyKeepsLastFigure() async {
        AnthropicCostsURLProtocol.queue([(200, page(["400"])), (401, "{}")])
        let service = makeService()

        await service.refresh()
        await service.refresh()

        #expect(service.spend?.balanceSpendUsd == 4.0)
        #expect(service.lastError?.contains("sk-ant-admin") == true)
    }

    @Test("an unreadable body is reported, not counted as zero")
    func unreadableBody() async {
        AnthropicCostsURLProtocol.queue([(200, "not json")])
        let service = makeService()

        await service.refresh()

        #expect(service.spend == nil)
        #expect(service.lastError != nil)
    }

    @Test("without a key nothing is fetched and no spend is reported")
    func missingKeyReportsNothing() async {
        AnthropicCostsURLProtocol.queue([])
        let service = makeService(key: nil)

        await service.refresh()

        #expect(service.spend == nil)
        #expect(AnthropicCostsURLProtocol.requests.isEmpty)
    }
}

@Suite("Paid spend lineup")
struct PaidSpendLineupTests {
    private let since = Date(timeIntervalSince1970: 0)

    private func line(_ provider: String, _ label: String, _ cost: Double = 0) -> PaidApiSpend {
        PaidApiSpend(provider: provider, label: label, costUsd: cost, calls: 0, totalTokens: 0, since: since,
                     latestAt: nil, balanceUsd: nil, balanceCurrency: nil, balanceObservedAt: nil,
                     balanceAvailable: nil, balanceSpendUsd: nil, balanceSpendSince: nil)
    }

    @Test("billed API spends show without the quota server")
    func billedSpendsWithoutQuotaServer() {
        let list = PaidSpendLineup.resolve(cockpitSpends: nil, billedOpenAI: line("openai", "OpenAI API", 3),
                                           billedAnthropic: line("anthropic", "Anthropic API", 7))

        #expect(list.map(\.provider) == ["openai", "anthropic"])
    }

    @Test("nothing configured shows no paid card at all")
    func nothingConfigured() {
        #expect(PaidSpendLineup.resolve(cockpitSpends: nil, billedOpenAI: nil, billedAnthropic: nil).isEmpty)
    }

    @Test("billed figures replace the quota server's lines and keep the others")
    func billedReplacesServerLines() {
        let server = [line("deepseek", "DeepSeek API", 1), line("anthropic", "Anthropic API", 99), line("openai", "OpenAI API", 99)]
        let list = PaidSpendLineup.resolve(cockpitSpends: server, billedOpenAI: line("openai", "OpenAI API", 3),
                                           billedAnthropic: line("anthropic", "Anthropic API", 7))

        #expect(list.map(\.costUsd) == [1, 3, 7])
    }

    @Test("with the quota server on, an OpenAI slot is kept at $0 until known")
    func openAIPlaceholderWithServer() {
        let list = PaidSpendLineup.resolve(cockpitSpends: [line("deepseek", "DeepSeek API", 1)], billedOpenAI: nil, billedAnthropic: nil)

        #expect(list.map(\.provider) == ["deepseek", "openai"])
    }
}
