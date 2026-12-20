import SwiftUI
import AppKit
import MoraxCockpitKit

/// Carte Muse Code (Meta) réduite à l'essentiel : le seul % d'utilisation,
/// affiché comme les autres jauges (grand % au centre de l'arc).
///
/// Aucun endpoint ne servant les fenêtres d'abonnement Meta automatiquement,
/// le % est relevé à la main depuis `dev.meta.ai/usage` via le curseur en
/// Réglages > Compteurs IA ; le bouton dédié rouvre la page officielle.
public struct MetaMuseCreditCard: View {
    @AppStorage(MetaMuseManualQuota.percentKey) private var manualPercent: Double = MetaMuseManualQuota.unset
    @AppStorage(MetaMuseManualQuota.updatedAtKey) private var manualUpdatedAt: Double = 0

    private var settings = AppSettings.shared

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dashboardScale) private var scaleMetrics

    public init() {}

    private var isDarkMode: Bool {
        colorScheme == .dark
    }

    private var hasValue: Bool {
        manualPercent >= 0
    }

    private var clampedPercent: Double {
        MetaMuseManualQuota.clamped(manualPercent)
    }

    public var body: some View {
        let iconSize = scaleMetrics.scaled(28, min: 22)
        let strokeWidth = max(6.0, 9.0 * scaleMetrics.scale)

        VStack(alignment: .leading, spacing: scaleMetrics.scaled(12, min: 8)) {
            // Header Row
            HStack(alignment: .center, spacing: scaleMetrics.scaled(10, min: 6)) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: isDarkMode
                                ? [Color(hex: "#0082FB").opacity(0.25), Color(hex: "#00E5FF").opacity(0.20)]
                                : [MoraxTheme.deepIndigo.opacity(0.18), MoraxTheme.electricCyan.opacity(0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: iconSize, height: iconSize)

                    Image(systemName: "terminal.fill")
                        .font(.system(size: scaleMetrics.fontSize(12.5, min: 10), weight: .bold))
                        .foregroundStyle(MoraxTheme.electricBlue)
                }

                Text("MUSE CODE")
                    .font(.system(size: scaleMetrics.fontSize(12.5, min: 10), weight: .black, design: .rounded))
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Spacer(minLength: 4)

                Button(action: openInBrowser) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: scaleMetrics.fontSize(10.5, min: 9), weight: .bold))
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .padding(scaleMetrics.isCompact ? 4 : 5)
                        .background(MoraxTheme.surfaceSubtle)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(MoraxTheme.border.opacity(0.8), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .help("Ouvrir la page Usage Meta (pourcentage de l'abonnement)")
            }

            // Gauge
            VStack(spacing: scaleMetrics.scaled(6, min: 4)) {
                ZStack {
                    CleanArcRingShape(startAngle: 140, sweepAngle: 260)
                        .stroke(
                            isDarkMode ? Color.white.opacity(0.08) : Color.black.opacity(0.10),
                            style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                        )

                    if hasValue {
                        CleanArcRingShape(startAngle: 140, sweepAngle: 260 * clampedPercent / 100)
                            .stroke(
                                LinearGradient(
                                    colors: isDarkMode
                                    ? [Color(hex: "#0082FB"), Color(hex: "#00E5FF")]
                                    : [Color(hex: "#1D4ED8"), Color(hex: "#0284C7")],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                            )
                    }

                    Text(hasValue ? MetaMuseManualQuota.formatted(manualPercent) : "—")
                        .font(.system(size: scaleMetrics.fontSize(26, min: 18), weight: .black, design: .rounded))
                        .foregroundStyle(hasValue ? MoraxTheme.textPrimary : MoraxTheme.textMuted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                .frame(height: scaleMetrics.metaMuseGaugeHeight)

                Text(MetaMuseManualQuota.updatedLabel(at: manualUpdatedAt > 0 ? Date(timeIntervalSince1970: manualUpdatedAt) : nil))
                    .font(.system(size: scaleMetrics.fontSize(10, min: 8.5)))
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(scaleMetrics.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MoraxTheme.surface)
        .clipShape(.rect(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(MoraxTheme.border, lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(hasValue
            ? String(localized: "Muse Code : \(MetaMuseManualQuota.formatted(manualPercent)) utilisés")
            : String(localized: "Muse Code : pourcentage non renseigné")))
    }

    private func openInBrowser() {
        guard let url = settings.metamuseUsageURL else { return }
        NSWorkspace.shared.open(url)
    }
}
