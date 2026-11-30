import Foundation

/// The paid-API cards of the dashboard. Billed figures read with the user's own admin
/// keys (OpenAI, Anthropic) show whenever they exist; the optional quota server's
/// lines only while its card is on, with the billed figures replacing its own.
public enum PaidSpendLineup {
    public static func resolve(
        cockpitSpends: [PaidApiSpend]?,
        billedOpenAI: PaidApiSpend?,
        billedAnthropic: PaidApiSpend?,
        now: Date = Date()
    ) -> [PaidApiSpend] {
        var list = cockpitSpends ?? []
        if let billedOpenAI {
            list = list.filter { !PaidApiSpend.isOpenAIAPI($0) } + [billedOpenAI]
        }
        if let billedAnthropic {
            list = list.filter { !PaidApiSpend.isAnthropicAPI($0) } + [billedAnthropic]
        }
        // With the quota server on, an OpenAI slot is always shown, at $0 until known.
        if cockpitSpends != nil, !list.contains(where: mentionsOpenAI) {
            list.append(openAIPlaceholder(now: now))
        }
        return list
    }

    private static func mentionsOpenAI(_ spend: PaidApiSpend) -> Bool {
        spend.provider.lowercased().contains("openai") || spend.label.lowercased().contains("openai")
    }

    private static func openAIPlaceholder(now: Date) -> PaidApiSpend {
        PaidApiSpend(
            provider: "openai",
            label: "OpenAI API",
            costUsd: 0.0,
            calls: 0,
            totalTokens: 0,
            since: now,
            latestAt: nil,
            balanceUsd: nil,
            balanceCurrency: "USD",
            balanceObservedAt: nil,
            balanceAvailable: true,
            balanceSpendUsd: 0.0,
            balanceSpendSince: nil
        )
    }
}
