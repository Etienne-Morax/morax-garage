import SwiftUI
import MoraxCockpitKit

/// « Libérer l'espace » : measures what Claude Code sessions, idle projects and refillable
/// caches hold, lets the user pick categories, then deletes them for good. Closing the sheet never stops a purge.
/// It also empties what Morax itself put in the Trash, and only that.
struct ClaudeSpacePurgeSheet: View {
    @Bindable var model: ClaudeSpacePurgeModel
    @State private var trashModel = MoraxTrashModel.shared
    @State private var advisor = SpaceAdvisorStateService.shared
    @Environment(\.dismiss) private var dismiss

    static let width: CGFloat = 560
    static let listMaxHeight: CGFloat = 420
    /// Rough height of one category row, used to size the list before it scrolls.
    static let estimatedRowHeight: CGFloat = 92
    static let estimatedSkippedHeight: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Divider().overlay(MoraxTheme.border)
            content
            Divider().overlay(MoraxTheme.border)
            SafeSpaceAdvisorSection(advisor: advisor, onTrashed: { trashModel.refresh() })
            Divider().overlay(MoraxTheme.border)
            MoraxTrashSection(model: trashModel)
            SpaceReturnsEntry()
        }
        .padding(24)
        .frame(width: Self.width)
        .background(MoraxTheme.surface)
        .task {
            if model.phase == .idle { model.analyse() }
        }
        .onDisappear {
            // A plan or a result is only meaningful while the sheet shows it.
            if model.phase == .ready || model.phase == .finished { model.reset() }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.badge.minus")
                .font(.title)
                .foregroundStyle(MoraxTheme.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Libérer l'espace")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(MoraxTheme.textPrimary)
                Text("Ce qui se régénère seul : dépendances et builds des worktrees Claude et des projets, simulateurs, caches d'outils et d'apps. Suppression définitive, sans passer par la Corbeille.")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .analysing:
            progress(note: "L'analyse ne supprime rien.")
        case .ready:
            if let plan = model.plan, !plan.targets.isEmpty {
                ClaudePurgePlanView(model: model, plan: plan, onCancel: { dismiss() })
            } else {
                nothingToFree
            }
        case .purging:
            progress(note: "Vous pouvez fermer cette fenêtre : la suppression continue.")
        case .finished:
            if let result = model.result {
                ClaudePurgeResultView(result: result, onAnalyseAgain: { model.reset(); model.analyse() }, onClose: { dismiss() })
            }
        }
    }

    private func progress(note: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.statusText)
                    .font(.callout)
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Text(note)
                .font(.caption)
                .foregroundStyle(MoraxTheme.textSecondary)
            HStack {
                Spacer()
                Button("Fermer") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
    }

    private var nothingToFree: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Rien de lourd à libérer : aucun build, cache ou simulateur régénérable à supprimer.", systemImage: "checkmark.circle")
                .font(.callout)
                .foregroundStyle(MoraxTheme.textPrimary)
            HStack {
                Spacer()
                Button("Fermer") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}

/// The plan: total, one row per category, what was left alone, then the decision.
private struct ClaudePurgePlanView: View {
    @Bindable var model: ClaudeSpacePurgeModel
    let plan: ClaudePurgePlan
    let onCancel: () -> Void

    private var listIdealHeight: CGFloat {
        let rows = CGFloat(plan.categories.count) * ClaudeSpacePurgeSheet.estimatedRowHeight
        let skipped = plan.skipped.isEmpty ? 0 : ClaudeSpacePurgeSheet.estimatedSkippedHeight
        return min(rows + skipped, ClaudeSpacePurgeSheet.listMaxHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ClaudeSpacePurgeModel.formatted(model.selectedBytes))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .contentTransition(.numericText())
                Text("à libérer avec la sélection actuelle")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textSecondary)
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(plan.categories) { category in
                        ClaudePurgeCategoryRow(
                            category: category,
                            targets: plan.targets(in: category),
                            isSelected: model.selection.contains(category),
                            toggle: { withAnimation(.snappy) { model.toggle(category) } }
                        )
                    }
                    if !plan.skipped.isEmpty {
                        ClaudePurgeSkippedList(skipped: plan.skipped)
                    }
                }
            }
            // A sheet sizes to its content's ideal height, which a ScrollView reports as
            // nearly zero: give it one from the number of rows, capped so it scrolls.
            .frame(idealHeight: listIdealHeight, maxHeight: ClaudeSpacePurgeSheet.listMaxHeight)
            .fixedSize(horizontal: false, vertical: true)

            Text("Jamais touchés : le code, les branches, les conversations Claude, les originaux photo et vidéo, les dossiers en cours d'utilisation, les caches d'apps ouvertes et les données de l'app Claude.")
                .font(.caption)
                .foregroundStyle(MoraxTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Spacer()
                Button("Annuler", action: onCancel)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button(action: model.purge) {
                    Text("Supprimer \(ClaudeSpacePurgeModel.formatted(model.selectedBytes))")
                        .fontWeight(.bold)
                }
                .buttonStyle(.borderedProminent)
                .tint(MoraxTheme.oxbloodRed)
                .disabled(!model.canPurge)
                .help("Supprime définitivement les catégories cochées")
            }
        }
    }
}

private struct ClaudePurgeCategoryRow: View {
    let category: ClaudePurgeCategory
    let targets: [ClaudePurgeTarget]
    let isSelected: Bool
    let toggle: () -> Void
    @State private var isExpanded = false

    static let detailLimit = 40

    private var totalBytes: Int64 {
        targets.reduce(0) { $0 + $1.sizeBytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Toggle(category.title, isOn: Binding(get: { isSelected }, set: { _ in toggle() }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                Image(systemName: category.symbolName)
                    .frame(width: 18)
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(MoraxTheme.textPrimary)
                    Text(category.detail)
                        .font(.caption)
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(ClaudeSpacePurgeModel.formatted(totalBytes))
                        .font(.callout.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(MoraxTheme.textPrimary)
                    Text(Self.countLabel(category, targets.count))
                        .font(.caption2)
                        .foregroundStyle(MoraxTheme.textMuted)
                }
            }
            DisclosureGroup(isExpanded: $isExpanded) {
                detailList
            } label: {
                Text("Détail")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textSecondary)
            }
            .padding(.leading, 28)
        }
        .padding(10)
        .background(MoraxTheme.surfaceSubtle.opacity(isSelected ? 0.75 : 0.35))
        .clipShape(.rect(cornerRadius: 12))
    }

    private var detailList: some View {
        let sorted = targets.sorted { $0.sizeBytes > $1.sizeBytes }
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(sorted.prefix(Self.detailLimit)) { target in
                HStack(spacing: 8) {
                    Text(target.label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(ClaudeSpacePurgeModel.formatted(target.sizeBytes))
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(MoraxTheme.textSecondary)
            }
            if sorted.count > Self.detailLimit {
                Text("… et \(sorted.count - Self.detailLimit) autres")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textMuted)
            }
        }
        .padding(.top, 4)
    }

    static func countLabel(_ category: ClaudePurgeCategory, _ count: Int) -> String {
        switch category {
        case .simulators:
            return count > 1 ? String(localized: "\(count) actions simctl") : String(localized: "\(count) action simctl")
        case .claudeCodeVersions:
            return count > 1 ? String(localized: "\(count) versions") : String(localized: "\(count) version")
        default:
            return count > 1 ? String(localized: "\(count) dossiers") : String(localized: "\(count) dossier")
        }
    }
}

private struct ClaudePurgeSkippedList: View {
    let skipped: [ClaudePurgeSkip]
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(skipped.enumerated()), id: \.offset) { _, skip in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(skip.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MoraxTheme.textPrimary)
                        Text(skip.reason)
                            .font(.caption)
                            .foregroundStyle(MoraxTheme.textSecondary)
                    }
                }
            }
            .padding(.top, 4)
        } label: {
            Label("Laissés en place (\(skipped.count))", systemImage: "lock")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MoraxTheme.textSecondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ClaudePurgeResultView: View {
    let result: ClaudePurgeResult
    let onAnalyseAgain: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(result.failures.isEmpty ? MoraxTheme.successGreen : MoraxTheme.warningAmber)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(ClaudeSpacePurgeModel.formatted(result.freedBytes)) supprimés")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(MoraxTheme.textPrimary)
                    if let gain = result.volumeGainBytes, gain > 0 {
                        Text("Espace disponible sur le disque : +\(ClaudeSpacePurgeModel.formatted(gain))")
                            .font(.caption)
                            .foregroundStyle(MoraxTheme.textSecondary)
                    }
                }
            }
            if !result.failures.isEmpty {
                failures
            }
            HStack(spacing: 12) {
                Spacer()
                Button("Analyser à nouveau", action: onAnalyseAgain)
                    .buttonStyle(.bordered)
                Button("Fermer", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .tint(MoraxTheme.deepIndigo)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var failures: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(result.failures.count > 1 ? String(localized: "\(result.failures.count) éléments laissés en place") : String(localized: "\(result.failures.count) élément laissé en place"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(MoraxTheme.warningAmber)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(result.failures.enumerated()), id: \.offset) { _, failure in
                        Text("\(failure.label) : \(failure.message)")
                            .font(.caption)
                            .foregroundStyle(MoraxTheme.textSecondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
        }
    }
}

/// What Morax moved to the Trash: listed from its own ledger, re-checked, and deleted
/// for good only after a confirmation showing the count and size.
private struct MoraxTrashSection: View {
    @Bindable var model: MoraxTrashModel
    @State private var isConfirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Corbeille : ce que Morax y a mis")
                .font(.callout.weight(.semibold))
                .foregroundStyle(MoraxTheme.textPrimary)
            content
            Text("Le reste de la Corbeille n'est jamais touché. Les éléments mis à la Corbeille avant cette version n'y figurent pas.")
                .font(.caption2)
                .foregroundStyle(MoraxTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { if model.phase == .idle || model.phase == .finished { model.refresh() } }
        .confirmationDialog(
            "Vider la Corbeille Morax",
            isPresented: $isConfirming,
            titleVisibility: .visible
        ) {
            Button("Supprimer définitivement", role: .destructive) { model.emptyConfirmed() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text(model.confirmationPrompt ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .planning:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Vérification des éléments…")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textSecondary)
            }
        case .emptying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Suppression en cours…")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textSecondary)
            }
        case .ready:
            ready
        case .finished:
            finished
        }
    }

    @ViewBuilder
    private var ready: some View {
        if let plan = model.plan, plan.readyCount > 0 {
            HStack(alignment: .firstTextBaseline) {
                Text("\(plan.readyCount) élément(s) · \(ClaudeSpacePurgeModel.formatted(plan.readyBytes))")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(MoraxTheme.textPrimary)
                Spacer()
                Button("Vider…") { isConfirming = true }
                    .buttonStyle(.bordered)
                    .tint(MoraxTheme.oxbloodRed)
                    .disabled(!model.canEmpty)
                    .help("Supprime définitivement ces éléments, après confirmation")
            }
        } else {
            Text("Rien à vider : aucun élément vérifié que Morax a mis à la Corbeille.")
                .font(.caption)
                .foregroundStyle(MoraxTheme.textSecondary)
        }
        lines(model.skippedLines)
    }

    @ViewBuilder
    private var finished: some View {
        if let summary = model.summary {
            Text(summary.headline)
                .font(.callout)
                .foregroundStyle(MoraxTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            lines(summary.details)
        }
        if let error = model.errorMessage {
            Text(error)
                .font(.caption)
                .foregroundStyle(MoraxTheme.oxbloodRed)
        }
    }

    private func lines(_ texts: [String]) -> some View {
        ForEach(texts, id: \.self) { line in
            Text(line)
                .font(.caption)
                .foregroundStyle(MoraxTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The « Sûr » rows of Gain d'espace, from its last scan: moved to the Trash (and so into
/// the Morax ledger) after a confirmation. Other tiers stay in the Gain d'espace tab.
private struct SafeSpaceAdvisorSection: View {
    @Bindable var advisor: SpaceAdvisorStateService
    let onTrashed: () -> Void
    @State private var isConfirming = false

    var body: some View {
        let summary = advisor.summary
        VStack(alignment: .leading, spacing: 8) {
            Text("Gain d'espace : éléments sûrs")
                .font(.callout.weight(.semibold))
                .foregroundStyle(MoraxTheme.textPrimary)
            if advisor.isTrashing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Déplacement vers la Corbeille…")
                        .font(.caption)
                        .foregroundStyle(MoraxTheme.textSecondary)
                }
            } else if let error = advisor.lastTrashErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.oxbloodRed)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let result = advisor.lastTrashResult {
                let batch = TrashBatchSummary(result: result)
                Text(batch.headline)
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(batch.details, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(MoraxTheme.textSecondary)
                }
            } else if summary.selectableSafeBytes > 0 {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(summary.formattedSelectableSafe) selon la dernière analyse")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(MoraxTheme.textPrimary)
                    Spacer()
                    Button("Mettre à la Corbeille…") { isConfirming = true }
                        .buttonStyle(.bordered)
                        .help("Déplace vers la Corbeille les éléments classés « Sûr » ; vous pourrez ensuite les vider ci-dessous")
                }
            } else {
                Text("Rien de sûr à libérer dans la dernière analyse Gain d'espace.")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textSecondary)
            }
        }
        .confirmationDialog("Mettre à la Corbeille", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Mettre à la Corbeille") {
                advisor.selectAllSafe()
                advisor.executeSelectedTrash()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Déplacer vers la Corbeille les éléments « Sûr » de Gain d'espace (\(summary.formattedSelectableSafe)) ? Ils restent récupérables jusqu'au vidage.")
        }
        .onChange(of: advisor.isTrashing) { _, isTrashing in
            if !isTrashing { onTrashed() }
        }
    }
}
