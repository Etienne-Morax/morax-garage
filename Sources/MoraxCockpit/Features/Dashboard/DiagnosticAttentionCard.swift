import SwiftUI
import MoraxCockpitKit

struct DiagnosticAttentionCard: View {
    @State private var diagnostics = DiagnosticService.shared
    @State private var expandedFindingIDs: Set<String> = []
    @Environment(\.dashboardScale) private var scaleMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: scaleMetrics.scaled(12, min: 8)) {
            HStack {
                Label(diagnostics.findings.isEmpty ? String(localized: "Diagnostic système") : String(localized: "Points d'attention"),
                      systemImage: diagnostics.findings.isEmpty ? "checkmark.shield" : "exclamationmark.shield")
                    .font(.system(size: scaleMetrics.fontSize(14, min: 11.5), weight: .bold, design: .rounded))
                    .foregroundStyle(diagnostics.findings.isEmpty ? MoraxTheme.successGreen : MoraxTheme.warningAmber)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                
                Spacer(minLength: 6)
                
                if !diagnostics.findings.isEmpty {
                    Button("Tout masquer") {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            diagnostics.dismissAllFindings()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: scaleMetrics.fontSize(11, min: 9.5), weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(MoraxTheme.surfaceSubtle)
                    .clipShape(Capsule())
                    .help("Masquer tous les signaux actuels")
                }
                
                Text(statusText)
                    .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(MoraxTheme.textSecondary)
            }

            if diagnostics.findings.isEmpty {
                Text(diagnostics.historyAvailable ? String(localized: "Aucune anomalie détectée : tout fonctionne normalement.") : String(localized: "Observation en cours : données historiques insuffisantes pour établir un diagnostic."))
                    .font(.system(size: scaleMetrics.fontSize(12, min: 10.5)))
                    .foregroundStyle(MoraxTheme.textSecondary)
            } else {
                ForEach(diagnostics.findings) { finding in
                    findingRow(finding)
                }
            }
        }
        .padding(scaleMetrics.cardPadding)
        .background(MoraxTheme.surfaceSubtle.opacity(0.72))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(MoraxTheme.border.opacity(0.8), lineWidth: 1))
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }

    private var statusText: String {
        if diagnostics.findings.isEmpty {
            return diagnostics.historyAvailable ? "OK" : String(localized: "HISTORIQUE LIMITÉ")
        }
        let count = diagnostics.findings.count
        return count == 1 ? String(localized: "\(count) SIGNAL") : String(localized: "\(count) SIGNALS")
    }

    private func findingRow(_ finding: DiagnosticFinding) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 9) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if expandedFindingIDs.contains(finding.id) {
                            expandedFindingIDs.remove(finding.id)
                        } else {
                            expandedFindingIDs.insert(finding.id)
                        }
                    }
                } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: icon(for: finding.severity))
                            .foregroundStyle(color(for: finding.severity))
                            .frame(width: 16)
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text(finding.title)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(MoraxTheme.textPrimary)
                            Text(finding.explanation)
                                .font(.system(size: 11))
                                .foregroundStyle(MoraxTheme.textSecondary)
                                .multilineTextAlignment(.leading)
                        }
                        
                        Spacer()
                        
                        Image(systemName: expandedFindingIDs.contains(finding.id) ? "chevron.up" : "chevron.down")
                            .font(.caption)
                            .foregroundStyle(MoraxTheme.textMuted)
                            .padding(.top, 2)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Détails : \(finding.title)")

                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        diagnostics.dismissFinding(id: finding.id)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(MoraxTheme.textMuted)
                        .padding(5)
                        .background(MoraxTheme.surfaceSubtle.opacity(0.8))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Masquer ce signal")
                .accessibilityLabel("Masquer \(finding.title)")
            }

            if expandedFindingIDs.contains(finding.id) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Preuves observées")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MoraxTheme.textPrimary)
                    
                    ForEach(finding.evidence, id: \.self) {
                        Text("• \($0)").font(.caption).foregroundStyle(MoraxTheme.textSecondary)
                    }
                    
                    Text("Recommandation : \(finding.recommendation)")
                        .font(.caption)
                        .foregroundStyle(MoraxTheme.textSecondary)
                    
                    Text("Indice de confiance : \(confidenceText(finding.confidence))")
                        .font(.caption2)
                        .foregroundStyle(MoraxTheme.textMuted)
                    
                    HStack(spacing: 8) {
                        ForEach(finding.actions, id: \.self) { action in
                            Button(actionTitle(action)) {
                                handleAction(action)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(action == .none)
                        }
                        
                        Button("Masquer") {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                diagnostics.dismissFinding(id: finding.id)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.top, 2)
                }
                .padding(.leading, 25)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 5)
    }

    private func handleAction(_ action: DiagnosticAction) {
        switch action {
        case .openStorageMap:
            NotificationCenter.default.post(name: .moraxNavigateToTab, object: GarageNavigationItem.storageMap)
        case .reviewApplications:
            NotificationCenter.default.post(name: .moraxNavigateToTab, object: GarageNavigationItem.apps)
        case .inspect, .showDetails, .none:
            break
        }
    }

    private func icon(for severity: DiagnosticSeverity) -> String {
        switch severity {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .critical: "exclamationmark.octagon.fill"
        }
    }

    private func color(for severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .info: MoraxTheme.textSecondary
        case .warning: MoraxTheme.warningAmber
        case .critical: MoraxTheme.neonRose
        }
    }

    private func actionTitle(_ action: DiagnosticAction) -> String {
        switch action {
        case .inspect: String(localized: "Inspecter")
        case .showDetails: String(localized: "Détails")
        case .openStorageMap: String(localized: "Carte de stockage")
        case .reviewApplications: String(localized: "Voir l'application")
        case .none: String(localized: "Aucune action")
        }
    }

    private func confidenceText(_ confidence: DiagnosticConfidence) -> String {
        switch confidence {
        case .insufficientData: String(localized: "Données insuffisantes")
        case .low: String(localized: "Faible")
        case .medium: String(localized: "Modéré")
        case .high: String(localized: "Élevé")
        }
    }
}
