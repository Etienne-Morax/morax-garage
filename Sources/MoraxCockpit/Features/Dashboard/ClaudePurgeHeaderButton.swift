import SwiftUI
import MoraxCockpitKit

/// Dashboard header pill that opens the « Libérer l'espace » sheet.
struct ClaudePurgeHeaderButton: View {
    @State private var model = ClaudeSpacePurgeModel.shared
    @State private var isShowingSheet = false
    @State private var estimateModel = SpaceReclaimEstimateModel.shared
    @State private var advisor = SpaceAdvisorStateService.shared
    @State private var sheetRequest = SpaceSheetRequest.shared
    @Environment(\.dashboardScale) private var scaleMetrics

    var body: some View {
        let isPurging = model.phase == .purging
        let hPad: CGFloat = scaleMetrics.isVeryCompact ? 5 : (scaleMetrics.isCompact ? 6.5 : 9)
        let vPad: CGFloat = scaleMetrics.isCompact ? 4 : 5

        Button(action: { isShowingSheet = true }) {
            HStack(spacing: scaleMetrics.isCompact ? 3.5 : 5) {
                if isPurging {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "trash.fill")
                        .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .bold))
                }
                label(buttonText(isPurging: isPurging))
            }
            .foregroundStyle(MoraxTheme.neonRose)
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background(MoraxTheme.neonRose.opacity(0.16))
            .overlay(
                Capsule()
                    .stroke(MoraxTheme.neonRose.opacity(0.45), lineWidth: 1)
            )
            .clipShape(.capsule)
        }
        .buttonStyle(.plain)
        .help("Supprime ce qui se régénère seul : node_modules et builds des worktrees Claude et des projets inactifs, simulateurs éteints, symboles d'appareils, anciennes versions de Claude Code, DerivedData, caches d'outils de dev et d'apps. Vide aussi, après confirmation, ce que Morax a mis à la Corbeille, et seulement cela")
        .task(id: advisor.summary.selectableSafeBytes) {
            await estimateModel.refresh(safeToTrashBytes: advisor.summary.selectableSafeBytes)
        }
        // The low free space notification asks for this sheet (lot 4).
        .task(id: sheetRequest.isPending) {
            if sheetRequest.consume() { isShowingSheet = true }
        }
        .sheet(isPresented: $isShowingSheet, onDismiss: {
            Task { await estimateModel.refresh(safeToTrashBytes: advisor.summary.selectableSafeBytes) }
        }) {
            ClaudeSpacePurgeSheet(model: model)
        }
    }

    private func buttonText(isPurging: Bool) -> String {
        if scaleMetrics.availableWidth >= 860 {
            return isPurging ? String(localized: "Purge en cours…") : estimateModel.estimate.buttonTitle
        } else if scaleMetrics.availableWidth >= 660 {
            return isPurging ? String(localized: "Purge…") : String(localized: "Libérer")
        } else {
            return "Purge"
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}
