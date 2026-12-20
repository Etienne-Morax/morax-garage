import SwiftUI
import MoraxCockpitKit

/// Claude Pro/Max/Ultra limits as Claude Code reports them (5-hour and 7-day windows).
/// Shown only once the user turned the status line bridge on in Settings > Comptes.
struct ClaudeSubscriptionCard: View {
    let snapshot: ClaudeRateLimitSnapshot?
    @Environment(\.dashboardScale) private var scaleMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: scaleMetrics.scaled(10, min: 7)) {
            HStack {
                Text("ABONNEMENT CLAUDE")
                    .font(.system(size: scaleMetrics.fontSize(12, min: 10), weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 6)
                if let snapshot {
                    Text("Relevé \(snapshot.capturedAt.formatted(.relative(presentation: .named)))")
                        .font(.caption2)
                        .foregroundStyle(MoraxTheme.textMuted)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            if let snapshot, !snapshot.isEmpty {
                if let window = snapshot.fiveHour { windowRow(title: "Fenêtre 5 h", window: window) }
                if let window = snapshot.sevenDay { windowRow(title: "Semaine (7 j)", window: window) }
            } else {
                Text("En attente : la jauge se remplit après une réponse dans une session Claude Code (forfaits Pro, Max ou Ultra).")
                    .font(.caption).foregroundStyle(MoraxTheme.textSecondary)
            }
        }
        .padding(scaleMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MoraxTheme.surface)
        .clipShape(.rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(MoraxTheme.border, lineWidth: 1))
    }

    private func windowRow(title: LocalizedStringKey, window: ClaudeRateLimitWindow) -> some View {
        let fraction = min(max(window.usedPercentage / 100, 0), 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(MoraxTheme.textPrimary)
                Spacer()
                Text("\(Int(window.usedPercentage.rounded())) %")
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(color(for: fraction))
            }
            ProgressView(value: fraction)
                .tint(color(for: fraction))
            if let resetsAt = window.resetsAt {
                Text("Réinitialisation \(resetsAt.formatted(.relative(presentation: .named)))")
                    .font(.caption2).foregroundStyle(MoraxTheme.textMuted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func color(for fraction: Double) -> Color {
        switch fraction {
        case ..<0.7: return .green
        case ..<0.9: return .orange
        default: return .red
        }
    }
}
