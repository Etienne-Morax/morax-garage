import SwiftUI
import MoraxCockpitKit

/// Carte affichant les dépenses et le solde d'une API à l'appel (ex. DeepSeek API),
/// avec une jauge visuelle et une télémétrie détaillée.
public struct PaidSpendCard: View {
    public let spend: PaidApiSpend
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dashboardScale) private var scaleMetrics

    public init(spend: PaidApiSpend) {
        self.spend = spend
    }

    private var isDarkMode: Bool {
        colorScheme == .dark
    }

    private var isCompactLayout: Bool {
        scaleMetrics.useCompactCreditCardLayout
    }

    private var activeRingWidth: CGFloat {
        isCompactLayout ? scaleMetrics.compactCreditDialRingWidth : scaleMetrics.creditDialRingWidth
    }

    private var activeRingHeight: CGFloat {
        isCompactLayout ? scaleMetrics.compactCreditDialRingHeight : scaleMetrics.creditDialRingHeight
    }

    /// Inner width of the spend ring, scaled proportionally so the amount never overlaps the arc.
    private var dialReadoutMaxWidth: CGFloat {
        activeRingWidth * 0.74
    }

    public var body: some View {
        let fromBalance = spend.balanceSpendUsd != nil
        let amount = spend.balanceSpendUsd ?? spend.costUsd
        let currency = spend.balanceCurrency ?? "USD"
        let isDepleted = spend.balanceAvailable == false
        let iconSize = isCompactLayout ? scaleMetrics.scaled(22, min: 18) : scaleMetrics.scaled(28, min: 22)

        VStack(alignment: .leading, spacing: isCompactLayout ? scaleMetrics.scaled(8, min: 6) : scaleMetrics.scaled(12, min: 8)) {
            // Header Row
            HStack(alignment: .center, spacing: isCompactLayout ? 5 : scaleMetrics.scaled(10, min: 6)) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: isDarkMode
                                ? [Color(hex: "#00E5FF").opacity(0.25), Color(hex: "#3B82F6").opacity(0.20)]
                                : [MoraxTheme.electricCyan.opacity(0.18), MoraxTheme.electricBlue.opacity(0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: iconSize, height: iconSize)

                    Image(systemName: "cpu.fill")
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(10.5, min: 8.5) : scaleMetrics.fontSize(12.5, min: 10), weight: .bold))
                        .foregroundStyle(MoraxTheme.electricBlue)
                }

                HStack(spacing: 5) {
                    Text(spend.label.uppercased())
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(11, min: 9) : scaleMetrics.fontSize(12.5, min: 10), weight: .black, design: .rounded))
                        .foregroundStyle(MoraxTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if !isCompactLayout {
                        ViewThatFits(in: .horizontal) {
                            callBadge
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                }

                Spacer(minLength: 4)

                // Status Badge (locked single-line so it never wraps vertically)
                let badgeFont = isCompactLayout ? scaleMetrics.fontSize(7.5, min: 6.8) : scaleMetrics.fontSize(8.5, min: 7.5)
                let badgeHPad: CGFloat = isCompactLayout ? 5 : scaleMetrics.scaled(7, min: 5.5)
                let badgeVPad: CGFloat = isCompactLayout ? 2.5 : 3.5

                if isDepleted {
                    HStack(spacing: isCompactLayout ? 3 : 4) {
                        Circle()
                            .fill(MoraxTheme.oxbloodRed)
                            .frame(width: isCompactLayout ? 4.5 : 5.5, height: isCompactLayout ? 4.5 : 5.5)
                        Text("ÉPUISÉ")
                            .font(.system(size: badgeFont, weight: .bold, design: .monospaced))
                            .foregroundStyle(MoraxTheme.oxbloodRed)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
                    .padding(.horizontal, badgeHPad)
                    .padding(.vertical, badgeVPad)
                    .background(MoraxTheme.oxbloodRed.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(MoraxTheme.oxbloodRed.opacity(0.3), lineWidth: 0.75)
                    )
                } else {
                    HStack(spacing: isCompactLayout ? 3 : 4) {
                        Circle()
                            .fill(MoraxTheme.successGreen)
                            .frame(width: isCompactLayout ? 4.5 : 5.5, height: isCompactLayout ? 4.5 : 5.5)
                        Text("SOLDE OK")
                            .font(.system(size: badgeFont, weight: .bold, design: .monospaced))
                            .foregroundStyle(MoraxTheme.successGreen)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
                    .padding(.horizontal, badgeHPad)
                    .padding(.vertical, badgeVPad)
                    .background(MoraxTheme.successGreen.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(MoraxTheme.successGreen.opacity(0.3), lineWidth: 0.75)
                    )
                }
            }

            // Content Body
            if isCompactLayout {
                VStack(alignment: .center, spacing: scaleMetrics.scaled(8, min: 6)) {
                    spendDialPod(amount: amount, currency: currency, fromBalance: fromBalance, isDepleted: isDepleted)
                    metadataColumn(fromBalance: fromBalance, currency: currency, isDepleted: isDepleted)
                }
            } else {
                HStack(alignment: .center, spacing: scaleMetrics.scaled(10, min: 7)) {
                    spendDialPod(amount: amount, currency: currency, fromBalance: fromBalance, isDepleted: isDepleted)
                        .frame(width: scaleMetrics.creditDialPodWidth)
                    metadataColumn(fromBalance: fromBalance, currency: currency, isDepleted: isDepleted)
                }
            }
        }
        .padding(isCompactLayout ? scaleMetrics.scaled(10, min: 8) : scaleMetrics.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MoraxTheme.surface)
        .clipShape(.rect(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(MoraxTheme.border, lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription(amount: amount, currency: currency, fromBalance: fromBalance, isDepleted: isDepleted))
    }

    @ViewBuilder
    private func metadataColumn(fromBalance: Bool, currency: String, isDepleted: Bool) -> some View {
        VStack(alignment: .leading, spacing: scaleMetrics.scaled(6, min: 4)) {
            if let balance = spend.balanceUsd {
                metadataRow(
                    icon: "creditcard",
                    label: "Solde restant",
                    value: balance.formatted(.currency(code: currency).presentation(.narrow)),
                    accent: isDepleted ? MoraxTheme.oxbloodRed : MoraxTheme.textPrimary
                )
            } else {
                metadataRow(
                    icon: "checkmark.circle.fill",
                    label: "Statut",
                    value: String(localized: "Prêt"),
                    accent: MoraxTheme.successGreen
                )
            }
            if spend.calls > 0 {
                metadataRow(
                    icon: "arrow.triangle.2.circlepath",
                    label: "Requêtes",
                    value: "\(spend.calls)",
                    accent: MoraxTheme.textSecondary
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Call Badge
    /// Dropped when the header is too narrow, so the provider name stays readable.
    private var callBadge: some View {
        Text("À L'APPEL")
            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                isDarkMode
                ? Color(hex: "#00E5FF").opacity(0.18)
                : MoraxTheme.electricCyan.opacity(0.14)
            )
            .foregroundStyle(MoraxTheme.electricBlue)
            .clipShape(.rect(cornerRadius: 3.5))
    }

    // MARK: - Spend Dial Pod
    @ViewBuilder
    private func spendDialPod(amount: Double, currency: String, fromBalance: Bool, isDepleted: Bool) -> some View {
        let strokeWidth = max(3.6, (isCompactLayout ? 4.4 : 5.0) * scaleMetrics.scale)
        VStack(spacing: 4) {
            ZStack {
                // Background Track Arc
                CleanArcRingShape(startAngle: 140, sweepAngle: 260)
                    .stroke(
                        isDarkMode ? Color.white.opacity(0.08) : Color.black.opacity(0.10),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )

                // Active Glowing Arc
                CleanArcRingShape(startAngle: 140, sweepAngle: 260 * 0.75)
                    .stroke(
                        LinearGradient(
                            colors: isDepleted
                                ? [MoraxTheme.oxbloodRed, Color(hex: "#EF4444")]
                                : (isDarkMode
                                    ? [Color(hex: "#00E5FF"), Color(hex: "#3B82F6")]
                                    : [Color(hex: "#0284C7"), Color(hex: "#0369A1")]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )

                // Central Readout
                VStack(spacing: 1) {
                    Text(amount.formatted(.currency(code: currency).presentation(.narrow)))
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(15.5, min: 12) : scaleMetrics.fontSize(18, min: 13), weight: .black, design: .rounded))
                        .foregroundStyle(MoraxTheme.textPrimary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: dialReadoutMaxWidth)

                    Text(fromBalance ? String(localized: "DÉPENSÉ") : String(localized: "COÛT MOIS"))
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(7, min: 6) : scaleMetrics.fontSize(7.5, min: 6.5), weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isDepleted ? MoraxTheme.oxbloodRed : (isDarkMode ? Color(hex: "#38BDF8") : Color(hex: "#0369A1")))
                }
            }
            .frame(width: activeRingWidth, height: activeRingHeight)
        }
        .padding(.vertical, isCompactLayout ? 5 : 4)
        .frame(maxWidth: .infinity)
        .background(MoraxTheme.surfaceSubtle.opacity(0.5))
        .clipShape(.rect(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(MoraxTheme.border.opacity(0.7), lineWidth: 0.75)
        )
    }

    // MARK: - Metadata Row
    private func metadataRow(icon: String, label: LocalizedStringKey, value: String, accent: Color) -> some View {
        HStack(spacing: scaleMetrics.scaled(6, min: 4)) {
            Image(systemName: icon)
                .font(.system(size: scaleMetrics.fontSize(9.5, min: 8)))
                .foregroundStyle(MoraxTheme.textMuted)
                .frame(width: scaleMetrics.scaled(14, min: 11))

            Text(label)
                .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .medium))
                .foregroundStyle(MoraxTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            Spacer(minLength: 4)

            Text(value)
                .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func accessibilityDescription(amount: Double, currency: String, fromBalance: Bool, isDepleted: Bool) -> String {
        var parts: [String] = [String(localized: "\(spend.label) : \(amount.formatted(.currency(code: currency))) dépensé")]
        if let balance = spend.balanceUsd {
            parts.append(String(localized: "solde restant \(balance.formatted(.currency(code: currency)))"))
        }
        if isDepleted {
            parts.append(String(localized: "crédit épuisé"))
        }
        parts.append(String(localized: "\(spend.calls) appels"))
        return parts.joined(separator: ", ")
    }
}
