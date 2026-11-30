import SwiftUI

/// Compact « Libérer l'espace » flow for the menu bar: analysis, a one-line confirmation
/// with the default selection, then the result. Category choices live in the dashboard.
public struct ClaudePurgeMenuSection: View {
    private let model: ClaudeSpacePurgeModel

    public init(model: ClaudeSpacePurgeModel = .shared) {
        self.model = model
    }

    public var body: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .analysing, .purging:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(model.statusText)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(MoraxTheme.textSecondary)
        case .ready:
            confirmation
        case .finished:
            outcome
        }
    }

    @ViewBuilder
    private var confirmation: some View {
        if model.selectedBytes > 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(ClaudeSpacePurgeModel.formatted(model.selectedBytes)) de builds, caches et restes de sessions Claude, à supprimer définitivement.")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Annuler") { model.reset() }
                        .buttonStyle(.bordered)
                    Button("Supprimer") { model.purge() }
                        .buttonStyle(.borderedProminent)
                        .tint(MoraxTheme.oxbloodRed)
                }
                .controlSize(.small)
            }
        } else {
            dismissible(String(localized: "Rien de lourd à libérer."))
        }
    }

    @ViewBuilder
    private var outcome: some View {
        if let result = model.result {
            let failures = result.failures.isEmpty ? "" : String(localized: " · \(result.failures.count) laissé(s) en place")
            dismissible("🧹 \(result.gainLine)\(failures)")
        }
    }

    private func dismissible(_ text: String) -> some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(MoraxTheme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("OK") { model.reset() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}
