import SwiftUI
import MoraxCockpitKit

/// Entry line mounted in the « Libérer l'espace » sheet: opens the « Pourquoi l'espace revient »
/// panel in its own sheet, so the main sheet keeps its height.
struct SpaceReturnsEntry: View {
    @State private var isShowingPanel = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Pourquoi l'espace revient")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(MoraxTheme.textPrimary)
                Text("Swap et mémoire, croissance des dossiers des agents IA, alerte d'espace libre.")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textSecondary)
            }
            Spacer()
            Button("Voir…") { isShowingPanel = true }
                .buttonStyle(.bordered)
        }
        .sheet(isPresented: $isShowingPanel) {
            SpaceReturnsPanel()
        }
    }
}

/// « Pourquoi l'espace revient » : memory and swap, the reviewed « Alléger la mémoire » list,
/// growth per hotspot, and the free space alert. Read when shown, never refreshed in a loop.
struct SpaceReturnsPanel: View {
    @State private var model = SpaceReturnsModel()
    @State private var monitor = SpaceWatchMonitor.shared
    @Environment(\.dismiss) private var dismiss

    static let width: CGFloat = 600
    static let maxHeight: CGFloat = 640

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Pourquoi l'espace revient")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(MoraxTheme.textPrimary)
                Spacer()
                Button("Fermer") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MemorySection(model: model)
                    Divider().overlay(MoraxTheme.border)
                    MemoryReliefSection(model: model)
                    Divider().overlay(MoraxTheme.border)
                    GrowthSection(model: model)
                    Divider().overlay(MoraxTheme.border)
                    FreeSpaceAlertSection(outcome: monitor.lastAlertOutcome)
                }
                .padding(.trailing, 6)
            }
            .frame(maxHeight: Self.maxHeight)
        }
        .padding(24)
        .frame(width: Self.width)
        .background(MoraxTheme.surface)
        .task { await model.loadOnAppear() }
    }
}

@Observable
@MainActor
final class SpaceReturnsModel {
    enum ReliefPhase: Equatable {
        case idle
        case planning
        case ready(MemoryReliefPlan)
        case relieving
        case finished([String])
    }

    private(set) var memory: MemoryPanelSnapshot?
    private(set) var rates: [SpaceGrowthRate] = []
    private(set) var lastMeasurement: Date?
    private(set) var reliefPhase: ReliefPhase = .idle
    var selection: Set<String> = []

    private let service = MemoryReliefService(control: SystemMemoryReliefControl())
    private let tracker = SpaceGrowthTracker.shared

    func loadOnAppear() async {
        let service = self.service
        let tracker = self.tracker
        async let snapshot = Task.detached(priority: .userInitiated) { await service.panelSnapshot() }.value
        async let growth = tracker.rates()
        async let last = tracker.lastMeasurementDate()
        memory = await snapshot
        rates = await growth
        lastMeasurement = await last
    }

    var selectedRows: [MemoryReliefCandidate] {
        guard case .ready(let plan) = reliefPhase else { return [] }
        return plan.candidates.filter { selection.contains($0.id) }
    }

    func findCandidates() {
        guard reliefPhase != .planning, reliefPhase != .relieving else { return }
        reliefPhase = .planning
        selection = []
        let service = self.service
        Task {
            let plan = await Task.detached(priority: .userInitiated) { await service.plan() }.value
            reliefPhase = .ready(plan)
        }
    }

    func relieveSelection() {
        let rows = selectedRows
        guard !rows.isEmpty else { return }
        reliefPhase = .relieving
        let service = self.service
        Task {
            let report = await Task.detached(priority: .userInitiated) { await service.relieve(rows) }.value
            reliefPhase = .finished(MemoryReliefService.summaryLines(for: report))
            selection = []
            await loadOnAppear()
        }
    }
}

// MARK: - Sections

private struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(MoraxTheme.textPrimary)
    }
}

private struct Caption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(MoraxTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private func formattedMemory(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
}

private struct MemorySection: View {
    let model: SpaceReturnsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: String(localized: "Mémoire"))
            if let memory = model.memory {
                Text("Swap : \(formattedMemory(memory.swapUsedBytes)) · pression mémoire \(memory.pressureLabel)")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(MoraxTheme.textPrimary)
                ForEach(memory.groups) { group in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(group.kind.title) · \(group.processCount) processus")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(MoraxTheme.textPrimary)
                            if group.kind == .other {
                                Caption(text: group.topProcesses.map { "\($0.name) \(formattedMemory($0.bytes))" }.joined(separator: " · "))
                            }
                        }
                        Spacer()
                        Text(formattedMemory(group.totalBytes))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(MoraxTheme.textSecondary)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Caption(text: String(localized: "Lecture de la mémoire…"))
                }
            }
            Caption(text: String(localized: "Le swap se résorbe de lui-même quand la pression mémoire retombe. Seul un redémarrage le vide immédiatement."))
        }
    }
}

private struct MemoryReliefSection: View {
    @Bindable var model: SpaceReturnsModel
    @State private var isConfirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: String(localized: "Alléger la mémoire"))
            Caption(text: String(localized: "Liste à relire : sessions Claude Code sans activité depuis \(MemoryReliefService.idleSessionHours) h, VM Colima sans conteneur, serveurs MCP dont la session est fermée. Jamais la session en cours, jamais un processus actif, rien de coché d'office."))
            content
        }
        .confirmationDialog("Alléger la mémoire", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Arrêter", role: .destructive) { model.relieveSelection() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text(MemoryReliefService.confirmationPrompt(for: model.selectedRows))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.reliefPhase {
        case .idle:
            Button("Chercher ce qui peut être arrêté") { model.findCandidates() }
                .buttonStyle(.bordered)
        case .planning, .relieving:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Caption(text: model.reliefPhase == .planning ? String(localized: "Mesure de l'activité (quelques secondes)…") : String(localized: "Arrêt en cours…"))
            }
        case .ready(let plan):
            ForEach(plan.candidates) { row in
                Toggle(isOn: binding(for: row.id)) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(row.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(MoraxTheme.textPrimary)
                            Spacer()
                            Text(formattedMemory(row.ramBytes))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(MoraxTheme.textSecondary)
                        }
                        Caption(text: row.detail)
                    }
                }
                .toggleStyle(.checkbox)
            }
            ForEach(plan.notes, id: \.self) { Caption(text: $0) }
            HStack {
                Button("Actualiser") { model.findCandidates() }
                Spacer()
                Button("Arrêter la sélection…") { isConfirming = true }
                    .buttonStyle(.bordered)
                    .tint(MoraxTheme.oxbloodRed)
                    .disabled(model.selectedRows.isEmpty)
            }
        case .finished(let lines):
            ForEach(lines, id: \.self) { Caption(text: $0) }
            Button("Chercher à nouveau") { model.findCandidates() }
                .buttonStyle(.bordered)
        }
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { model.selection.contains(id) },
            set: { isOn in
                if isOn { model.selection.insert(id) } else { model.selection.remove(id) }
            }
        )
    }
}

private struct GrowthSection: View {
    let model: SpaceReturnsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: String(localized: "Croissance depuis le dernier nettoyage"))
            if model.lastMeasurement == nil {
                Caption(text: String(localized: "Première mesure dans la minute qui suit le lancement de l'app, puis toutes les \(Int(SpaceGrowthTracker.measurementInterval / 3600)) h."))
            }
            ForEach(model.rates) { rate in
                HStack(alignment: .firstTextBaseline) {
                    Text(rate.hotspot.title)
                        .font(.caption)
                        .foregroundStyle(MoraxTheme.textPrimary)
                    Spacer()
                    Text(Self.describe(rate))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(MoraxTheme.textSecondary)
                }
            }
            Caption(text: String(localized: "Mesure de taille de ces dossiers toutes les \(Int(SpaceGrowthTracker.measurementInterval / 3600)) h, sans scan complet. node_modules, .build et worktrees sont dans « Libérer l'espace »."))
        }
    }

    static func describe(_ rate: SpaceGrowthRate) -> String {
        guard let latest = rate.latestBytes else { return String(localized: "absent") }
        let size = ClaudeSpacePurgeModel.formatted(latest)
        switch rate.status {
        case .missing:
            return String(localized: "absent")
        case .firstMeasurement:
            return String(localized: "\(size) · tendance à la prochaine mesure")
        case .rate(let perDay, let since):
            let sign = perDay >= 0 ? "+" : "−"
            let daily = ClaudeSpacePurgeModel.formatted(Int64(abs(perDay)))
            return String(localized: "\(size) · \(sign)\(daily)/jour depuis le \(since.formatted(.dateTime.day().month(.abbreviated)))")
        }
    }
}

private struct FreeSpaceAlertSection: View {
    let outcome: FreeSpaceGuard.Outcome?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(text: String(localized: "Alerte d'espace libre"))
            Caption(text: String(localized: "Notification quand l'espace libre passe sous la réserve disque des Réglages (\(Int(FreeSpaceGuard.configuredThresholdGB())) Go), au plus une fois par \(Int(FreeSpaceGuard.alertRepeatInterval / 3600)) h. Un clic ouvre « Libérer l'espace », rien n'est supprimé."))
            if outcome == .permissionDenied {
                Caption(text: String(localized: "Notifications refusées pour Morax Garage : l'espace libre est sous la réserve. Autorisez-les dans Réglages Système › Notifications pour être prévenu."))
            }
        }
    }
}
