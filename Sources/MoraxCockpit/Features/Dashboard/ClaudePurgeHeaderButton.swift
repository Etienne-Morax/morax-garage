import SwiftUI
import MoraxCockpitKit

/// Dashboard header pill that opens the « Libérer l'espace » sheet.
struct ClaudePurgeHeaderButton: View {
    @State private var model = ClaudeSpacePurgeModel.shared
    @State private var isShowingSheet = false
    @State private var estimateModel = SpaceReclaimEstimateModel.shared
    @State private var advisor = SpaceAdvisorStateService.shared
    @State private var sheetRequest = SpaceSheetRequest.shared

    var body: some View {
        let isPurging = model.phase == .purging
        Button(action: { isShowingSheet = true }) {
            HStack(spacing: 5) {
                if isPurging {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 10, weight: .bold))
                }
                ViewThatFits(in: .horizontal) {
                    label(isPurging ? String(localized: "Purge en cours…") : estimateModel.estimate.buttonTitle)
                    label(isPurging ? String(localized: "Purge en cours…") : String(localized: "Libérer l'espace"))
                    label(isPurging ? String(localized: "Purge…") : String(localized: "Libérer"))
                    label("Purge")
                }
            }
            .foregroundStyle(MoraxTheme.neonRose)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(MoraxTheme.neonRose.opacity(0.16))
            .overlay(
                Capsule()
                    .stroke(MoraxTheme.neonRose.opacity(0.45), lineWidth: 1)
            )
            .clipShape(.capsule)
        }
        .buttonStyle(.plain)
        .help("Supprime ce qui se régénère seul : node_modules et builds des worktrees Claude et des projets inactifs, simulateurs éteints, symboles d'appareils, anciennes versions de Claude Code, DerivedData, caches d'outils de dev et d'apps. Vide aussi, après confirmation, ce que Morax a mis à la Corbeille, et seulement cela")
        .fixedSize(horizontal: true, vertical: false)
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

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .lineLimit(1)
            .fixedSize()
    }
}
