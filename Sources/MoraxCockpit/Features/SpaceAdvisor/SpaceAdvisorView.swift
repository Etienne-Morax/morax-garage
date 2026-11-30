import AppKit
import SwiftUI
import MoraxCockpitKit

public struct SpaceAdvisorView: View {
    static let typedConfirmationSizeThreshold: Int64 = 5 * 1024 * 1024 * 1024

    @Bindable private var stateService = SpaceAdvisorStateService.shared
    @State private var confirmationText: String = ""
    @State private var pendingNativeCleanup: SpaceSuggestion? = nil

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            headerView

            Divider().overlay(MoraxTheme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sharedScanHubBar

                    if stateService.isTrashing {
                        trashingBanner
                    }

                    if let result = stateService.lastTrashResult {
                        trashCompletionBanner(result: result)
                    }

                    if let kind = stateService.runningNativeCleanup {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Nettoyage en cours : \(kind.displayTitle)…")
                                .font(.subheadline)
                                .foregroundStyle(MoraxTheme.textSecondary)
                        }
                    }
                    if let nativeResult = stateService.lastNativeCleanupResult {
                        nativeCleanupBanner(result: nativeResult)
                    }
                    if let errorMessage = stateService.lastTrashErrorMessage {
                        trashErrorBanner(message: errorMessage)
                    }

                    if !stateService.suggestions.isEmpty {
                        reclaimableSummaryCard
                        filterBar
                    }

                    suggestionsContent
                }
                .padding(20)
            }

            if stateService.selectedCount > 0 {
                Divider().overlay(MoraxTheme.border)
                selectionFooter
            }
        }
        .background(CleanMyMacBackground())
        .task {
            await StorageMapStateService.shared.restoreCacheFromDisk()
            stateService.refreshFromSharedState()
        }
        .sheet(isPresented: $stateService.isConfirmingTrash) {
            trashConfirmationSheet
        }
        .confirmationDialog(
            "Nettoyer avec la commande de l'outil",
            isPresented: Binding(
                get: { pendingNativeCleanup != nil },
                set: { if !$0 { pendingNativeCleanup = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingNativeCleanup
        ) { suggestion in
            Button("Nettoyer") {
                if case .nativeCleanup(let kind) = suggestion.actionKind {
                    stateService.runNativeCleanup(kind)
                }
                pendingNativeCleanup = nil
            }
            Button("Annuler", role: .cancel) { pendingNativeCleanup = nil }
        } message: { suggestion in
            Text("\(suggestion.title) : \(suggestion.riskReason) Rien ne passe par la Corbeille : la suppression est immédiate.")
        }
        .onChange(of: stateService.isConfirmingTrash) { _, isConfirming in
            if !isConfirming {
                confirmationText = ""
            }
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "wand.and.stars")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(MoraxTheme.accent)

                    Text("Gain d'espace & Recommandations")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(MoraxTheme.textPrimary)
                }

                HStack(spacing: 8) {
                    Text("Hub de scan unifié : chaque analyse met à jour Cleanup, Storage Map, Modèles IA, Applications et le Dashboard.")
                        .font(.subheadline)
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .lineLimit(2)

                    if let scanDate = stateService.formattedLastUnifiedScanDate {
                        Text("•")
                            .font(.caption2)
                            .foregroundStyle(MoraxTheme.textMuted)
                        HStack(spacing: 4) {
                            Image(systemName: "clock")
                                .font(.system(size: 10))
                            Text("Dernier scan : \(scanDate)")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(MoraxTheme.infoBlue)
                    }
                }
            }

            Spacer()

            HStack(spacing: 10) {
                if stateService.isScanning {
                    Button(role: .destructive) {
                        stateService.cancelScan()
                    } label: {
                        Label("Annuler", systemImage: "xmark.circle.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                } else {
                    Button {
                        stateService.runUnifiedScan(mode: .quick)
                    } label: {
                        Label("Scan Rapide", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("Scanne les caches Cleanup, modèles IA, applications, Xcode, Docker et fichiers orphelins")

                    Button {
                        stateService.runUnifiedScan(mode: .full)
                    } label: {
                        Label("Scan Complet (+ Disque)", systemImage: "internaldrive.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MoraxTheme.accent)
                    .foregroundStyle(MoraxTheme.onAccent)
                    .controlSize(.regular)
                    .help("Lance le Scan Rapide puis analyse tout le disque pour détecter les gros fichiers oubliés")
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(MoraxTheme.surface)
    }

    // MARK: - Shared Scan Hub

    private var sharedScanHubBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SCANS PARTAGÉS ENTRE LES ONGLETS")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(MoraxTheme.textSecondary)

                Spacer()

                if stateService.isScanning, let mode = stateService.activeScanMode {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("\(mode.displayName) en cours…")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MoraxTheme.infoBlue)
                    }
                }
            }

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 150), spacing: 10), count: 5),
                spacing: 10
            ) {
                ForEach(StorageScanDomain.allCases) { domain in
                    domainCard(domain)
                }
            }
        }
    }

    private func domainCard(_ domain: StorageScanDomain) -> some View {
        let status = stateService.domainStatuses[domain] ?? .idle

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: domain.iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(statusColor(for: status))

                Text(domain.displayName)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    stateService.scanDomain(domain)
                } label: {
                    if status.isScanning {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MoraxTheme.textSecondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(stateService.isScanning)
                .help("Rescanner uniquement \(domain.displayName)")
            }

            statusDescription(status)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let tabID = domain.tabID, let navItem = navigationItem(for: tabID) {
                Button {
                    NotificationCenter.default.post(name: .moraxNavigateToTab, object: navItem)
                } label: {
                    HStack(spacing: 4) {
                        Text("Ouvrir l'onglet")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9))
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MoraxTheme.infoBlue)
                }
                .buttonStyle(.plain)
            } else {
                Text("Analyse locale intégrée")
                    .font(.system(size: 10))
                    .foregroundStyle(MoraxTheme.textMuted)
            }
        }
        .padding(11)
        .cleanGlassCard(cornerRadius: 12)
    }

    @ViewBuilder
    private func statusDescription(_ status: UnifiedScanDomainStatus) -> some View {
        switch status {
        case .idle:
            HStack(spacing: 5) {
                Circle().fill(MoraxTheme.textMuted.opacity(0.6)).frame(width: 6, height: 6)
                Text("Non scanné")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MoraxTheme.textMuted)
            }
        case .scanning(let progress):
            Text(progress)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(MoraxTheme.infoBlue)
                .lineLimit(1)
                .truncationMode(.middle)
        case .completed(let date, let summary):
            VStack(alignment: .leading, spacing: 1) {
                Text(summary)
                    .font(.system(size: 11, weight: .semibold))
                    .tabularFigures()
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)
                Text(CleanupStateService.formatDate(date))
                    .font(.system(size: 9.5))
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .lineLimit(1)
            }
        case .failed(let error):
            Text(error)
                .font(.system(size: 10))
                .foregroundStyle(MoraxTheme.oxbloodRed)
                .lineLimit(1)
        }
    }

    private func statusColor(for status: UnifiedScanDomainStatus) -> Color {
        switch status {
        case .idle: return MoraxTheme.textMuted
        case .scanning: return MoraxTheme.infoBlue
        case .completed: return MoraxTheme.successGreen
        case .failed: return MoraxTheme.oxbloodRed
        }
    }

    // MARK: - Reclaimable Summary Hero Card

    private var reclaimableSummaryCard: some View {
        let summary = stateService.summary
        let total = max(1, Double(summary.totalBytes))
        let safeRatio = Double(summary.safeBytes) / total
        let rebuildRatio = Double(summary.rebuildBytes) / total
        let destructiveRatio = Double(summary.destructiveBytes) / total

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ESPACE POTENTIELLEMENT LIBÉRABLE")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .foregroundStyle(MoraxTheme.textSecondary)

                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(summary.formattedTotal)
                            .font(.system(size: 30, weight: .black, design: .monospaced))
                            .foregroundStyle(MoraxTheme.textPrimary)

                        Text(summary.suggestionCount > 1 ? String(localized: "\(summary.suggestionCount) recommandations") : String(localized: "\(summary.suggestionCount) recommandation"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(MoraxTheme.textSecondary)
                    }
                }

                Spacer()

                // Amounts count only rows the app can trash: the Trash itself, apps and
                // AI models are handled elsewhere and are never selected.
                HStack(spacing: 8) {
                    if summary.selectableSafeBytes > 0 {
                        Button {
                            stateService.selectAllSafe()
                        } label: {
                            Label("Sélectionner le sûr • \(summary.formattedSelectableSafe)", systemImage: "checkmark.shield.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MoraxTheme.successGreen)
                        .controlSize(.regular)
                    }
                    if summary.selectableRebuildBytes > 0 {
                        Button {
                            stateService.selectAllSafeAndRebuildable()
                        } label: {
                            Label("Sûr + à reconstruire • \(summary.formattedSelectableSafeAndRebuild)", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.bordered)
                        .tint(MoraxTheme.warningAmber)
                        .controlSize(.regular)
                        .help("Ajoute les caches et artefacts de build : ils se régénèrent, au prix d'un rebuild. Les éléments sensibles restent à cocher un par un.")
                    }
                }
            }

            // 3-segment risk breakdown bar
            GeometryReader { geo in
                HStack(spacing: 2) {
                    if safeRatio > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(MoraxTheme.successGreen)
                            .frame(width: max(6, geo.size.width * safeRatio))
                    }
                    if rebuildRatio > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(MoraxTheme.warningAmber)
                            .frame(width: max(6, geo.size.width * rebuildRatio))
                    }
                    if destructiveRatio > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(MoraxTheme.oxbloodRed)
                            .frame(width: max(6, geo.size.width * destructiveRatio))
                    }
                }
            }
            .frame(height: 10)
            .background(MoraxTheme.surfaceSubtle)
            .clipShape(Capsule())

            HStack(spacing: 20) {
                legendDot(color: MoraxTheme.successGreen, label: "Sûr (auto-régénéré)", value: summary.formattedSafe)
                legendDot(color: MoraxTheme.warningAmber, label: "Coût de reconstruction", value: summary.formattedRebuild)
                legendDot(color: MoraxTheme.oxbloodRed, label: "Sensible / Données utilisateur", value: summary.formattedDestructive)
                Spacer()
            }
        }
        .padding(18)
        .cleanGlassCard(cornerRadius: 16)
    }

    private func legendDot(color: Color, label: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(MoraxTheme.textSecondary)
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(MoraxTheme.textPrimary)
        }
    }

    // MARK: - Banners

    private var trashingBanner: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            Text("Mise à la Corbeille en cours (\(stateService.trashingProgress.done)/\(stateService.trashingProgress.total))…")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MoraxTheme.textPrimary)
            Spacer()
        }
        .padding(12)
        .background(MoraxTheme.infoBlue.opacity(0.12))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MoraxTheme.infoBlue.opacity(0.35), lineWidth: 1))
        .clipShape(.rect(cornerRadius: 10))
    }

    private func trashCompletionBanner(result: TrashBatchResult) -> some View {
        let summary = TrashBatchSummary(result: result)
        return HStack(spacing: 12) {
            Image(systemName: result.succeededCount > 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(result.succeededCount > 0 ? MoraxTheme.successGreen : MoraxTheme.warningAmber)

            VStack(alignment: .leading, spacing: 2) {
                Text(summary.headline)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(MoraxTheme.textPrimary)

                ForEach(summary.details, id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(MoraxTheme.warningAmber)
                }
            }

            Spacer()

            Button {
                stateService.dismissTrashFeedback()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(MoraxTheme.textSecondary)
        }
        .padding(12)
        .background(MoraxTheme.successGreen.opacity(0.12))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MoraxTheme.successGreen.opacity(0.35), lineWidth: 1))
        .clipShape(.rect(cornerRadius: 10))
    }

    private func nativeCleanupBanner(result: NativeCleanupResult) -> some View {
        let isDone = result.outcome == .completed
        return HStack(spacing: 12) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isDone ? MoraxTheme.successGreen : MoraxTheme.warningAmber)
            Text(result.summary)
                .font(.subheadline)
                .foregroundStyle(MoraxTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                stateService.dismissNativeCleanupResult()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(MoraxTheme.textSecondary)
        }
        .padding(12)
        .background((isDone ? MoraxTheme.successGreen : MoraxTheme.warningAmber).opacity(0.12))
        .clipShape(.rect(cornerRadius: 10))
    }

    private func trashErrorBanner(message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(MoraxTheme.oxbloodRed)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MoraxTheme.textPrimary)
            Spacer()
            Button {
                stateService.dismissTrashFeedback()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(MoraxTheme.textSecondary)
        }
        .padding(12)
        .background(MoraxTheme.oxbloodRed.opacity(0.12))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MoraxTheme.oxbloodRed.opacity(0.35), lineWidth: 1))
        .clipShape(.rect(cornerRadius: 10))
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterChip(
                            title: String(localized: "Toutes les sources"),
                            isActive: stateService.selectedSourceFilter == nil
                        ) {
                            stateService.selectedSourceFilter = nil
                        }

                        ForEach(SpaceSuggestionSource.allCases) { source in
                            filterChip(
                                title: source.displayName,
                                icon: source.iconName,
                                tint: source.color,
                                isActive: stateService.selectedSourceFilter == source
                            ) {
                                stateService.selectedSourceFilter =
                                    (stateService.selectedSourceFilter == source) ? nil : source
                            }
                        }
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(MoraxTheme.textMuted)
                    TextField("Filtrer…", text: $stateService.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(MoraxTheme.surfaceSubtle)
                .clipShape(.rect(cornerRadius: 8))
                .frame(width: 190)
            }

            HStack(spacing: 6) {
                Text("Risque :")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MoraxTheme.textSecondary)

                filterChip(title: String(localized: "Tous"), isActive: stateService.selectedRiskFilter == nil) {
                    stateService.selectedRiskFilter = nil
                }
                filterChip(title: String(localized: "Sûr"), tint: MoraxTheme.successGreen, isActive: stateService.selectedRiskFilter == .safe) {
                    stateService.selectedRiskFilter = stateService.selectedRiskFilter == .safe ? nil : .safe
                }
                filterChip(title: String(localized: "Coût"), tint: MoraxTheme.warningAmber, isActive: stateService.selectedRiskFilter == .rebuildCost) {
                    stateService.selectedRiskFilter = stateService.selectedRiskFilter == .rebuildCost ? nil : .rebuildCost
                }
                filterChip(title: String(localized: "Sensible"), tint: MoraxTheme.oxbloodRed, isActive: stateService.selectedRiskFilter == .destructive) {
                    stateService.selectedRiskFilter = stateService.selectedRiskFilter == .destructive ? nil : .destructive
                }
            }
        }
    }

    private func filterChip(
        title: String,
        icon: String? = nil,
        tint: Color = MoraxTheme.infoBlue,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10))
                }
                Text(title)
                    .font(.system(size: 11, weight: isActive ? .bold : .medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isActive ? tint.opacity(0.20) : MoraxTheme.surfaceSubtle.opacity(0.75))
            .foregroundStyle(isActive ? MoraxTheme.textPrimary : MoraxTheme.textSecondary)
            .overlay(
                Capsule().stroke(isActive ? tint.opacity(0.6) : MoraxTheme.border.opacity(0.5), lineWidth: 1)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Suggestions List & Empty States

    @ViewBuilder
    private var suggestionsContent: some View {
        let items = stateService.filteredSuggestions

        if stateService.suggestions.isEmpty {
            emptyRecommendationsState
        } else if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(MoraxTheme.textMuted)
                Text("Aucune recommandation ne correspond à ces filtres")
                    .font(.headline)
                    .foregroundStyle(MoraxTheme.textPrimary)
                Button("Réinitialiser les filtres") {
                    stateService.selectedSourceFilter = nil
                    stateService.selectedRiskFilter = nil
                    stateService.searchQuery = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(items) { suggestion in
                    SpaceSuggestionRow(
                        suggestion: suggestion,
                        onToggleSelection: {
                            stateService.toggleSelection(id: suggestion.id)
                        },
                        onRevealInFinder: {
                            revealInFinder(suggestion.urls)
                        },
                        onOpenTab: { tabID in
                            if let item = navigationItem(for: tabID) {
                                NotificationCenter.default.post(name: .moraxNavigateToTab, object: item)
                            }
                        },
                        onNativeCleanup: {
                            pendingNativeCleanup = suggestion
                        },
                        isNativeCleanupBusy: stateService.runningNativeCleanup != nil
                    )
                }
            }
        }
    }

    private var emptyRecommendationsState: some View {
        VStack(spacing: 14) {
            if stateService.isScanning {
                ProgressView()
                    .controlSize(.large)
                Text("Analyse du stockage en cours…")
                    .font(.headline)
                    .foregroundStyle(MoraxTheme.textPrimary)
                Text("Les recommandations apparaîtront automatiquement dès qu'un premier domaine termine.")
                    .font(.subheadline)
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .multilineTextAlignment(.center)
            } else if stateService.isRefreshingSuggestions {
                ProgressView()
                    .controlSize(.large)
                Text("Préparation des recommandations…")
                    .font(.headline)
                    .foregroundStyle(MoraxTheme.textPrimary)
                Text("Agrégation des caches et données disque en arrière-plan.")
                    .font(.subheadline)
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .multilineTextAlignment(.center)
            } else {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 40))
                    .foregroundStyle(MoraxTheme.accent)
                Text("Prêt à analyser votre Mac")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(MoraxTheme.textPrimary)
                Text("Lancez un Scan Rapide pour cibler les caches, Xcode, Docker, modèles IA et restes d'applications, ou un Scan Complet pour inclure les gros fichiers oubliés sur le disque.")
                    .font(.subheadline)
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)

                HStack(spacing: 12) {
                    Button {
                        stateService.runUnifiedScan(mode: .quick)
                    } label: {
                        Label("Lancer un Scan Rapide", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        stateService.runUnifiedScan(mode: .full)
                    } label: {
                        Label("Scan Complet (+ Disque)", systemImage: "internaldrive.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MoraxTheme.accent)
                    .foregroundStyle(MoraxTheme.onAccent)
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
        .cleanGlassCard(cornerRadius: 16)
    }

    // MARK: - Selection Footer

    private var selectionFooter: some View {
        let formattedTotal = ByteCountFormatter.string(
            fromByteCount: stateService.selectedTrashableBytes,
            countStyle: .file
        )

        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(stateService.selectedCount) recommandation(s) sélectionnée(s) — \(formattedTotal) à mettre à la Corbeille")
                    .font(.subheadline.weight(.bold))
                    .tabularFigures()
                    .foregroundStyle(MoraxTheme.textPrimary)

                Text("Déplacement sécurisé vers la Corbeille macOS via SafetyGate.")
                    .font(.caption2)
                    .foregroundStyle(MoraxTheme.textSecondary)
            }

            Spacer()

            Button("Tout désélectionner") {
                stateService.deselectAll()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Button {
                stateService.isConfirmingTrash = true
            } label: {
                Label("Mettre à la Corbeille (\(formattedTotal))", systemImage: "trash.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(MoraxTheme.oxbloodRed)
            .controlSize(.regular)
            .disabled(stateService.isTrashing)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(MoraxTheme.surface)
    }

    // MARK: - Confirmation Sheet

    /// The word the user types to confirm, in the app's language; the French word
    /// is accepted everywhere so muscle memory keeps working.
    static func isDeleteConfirmation(_ text: String) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return typed == "SUPPRIMER" || typed == String(localized: "SUPPRIMER").uppercased()
    }

    private var trashConfirmationSheet: some View {
        let riskSummary = stateService.selectionRiskSummary
        let hasDestructive = stateService.hasSelectedDestructiveItems
        let totalBytes = stateService.selectedTrashableBytes
        let isLargeBatch = totalBytes >= Self.typedConfirmationSizeThreshold
        let needsTypedConfirmation = hasDestructive || isLargeBatch
        let isConfirmed = !needsTypedConfirmation
            || Self.isDeleteConfirmation(confirmationText)

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: hasDestructive ? "exclamationmark.octagon.fill" : "trash.circle.fill")
                    .font(.title)
                    .foregroundStyle(hasDestructive ? MoraxTheme.oxbloodRed : MoraxTheme.warningAmber)

                VStack(alignment: .leading, spacing: 2) {
                    Text(needsTypedConfirmation ? String(localized: "Confirmation requise") : String(localized: "Confirmer la mise à la Corbeille"))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(MoraxTheme.textPrimary)
                    Text("Les éléments seront déplacés vers la Corbeille macOS. Rien n'est supprimé définitivement.")
                        .font(.caption)
                        .foregroundStyle(MoraxTheme.textSecondary)
                }
            }

            Divider().overlay(MoraxTheme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(stateService.selectedSuggestions) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.source.iconName)
                                .font(.caption)
                                .foregroundStyle(item.source.color)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(MoraxTheme.textPrimary)
                                Text("\(item.itemCount) élément(s) • \(item.riskTier.title)")
                                    .font(.caption2)
                                    .foregroundStyle(MoraxTheme.textSecondary)
                            }
                            Spacer()
                            Text(item.formattedSize)
                                .font(.caption.weight(.bold))
                                .tabularFigures()
                                .foregroundStyle(MoraxTheme.textPrimary)
                        }
                    }
                }
            }
            .frame(maxHeight: 190)

            VStack(spacing: 6) {
                if riskSummary.safe > 0 {
                    confirmationRiskRow(
                        color: MoraxTheme.successGreen,
                        label: "Éléments sûrs",
                        bytes: riskSummary.safe
                    )
                }
                if riskSummary.rebuild > 0 {
                    confirmationRiskRow(
                        color: MoraxTheme.warningAmber,
                        label: "Coût de reconstruction",
                        bytes: riskSummary.rebuild
                    )
                }
                if riskSummary.destructive > 0 {
                    confirmationRiskRow(
                        color: MoraxTheme.oxbloodRed,
                        label: "Données sensibles",
                        bytes: riskSummary.destructive
                    )
                }
            }
            .padding(12)
            .background(MoraxTheme.surfaceSubtle)
            .clipShape(.rect(cornerRadius: 8))

            if needsTypedConfirmation {
                VStack(alignment: .leading, spacing: 6) {
                    Text(hasDestructive
                         ? String(localized: "Certains éléments sélectionnés contiennent des fichiers personnels ou données non régénérées.")
                         : String(localized: "Lot volumineux (≥ 5 Go) — vérifiez votre sélection avant de continuer."))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MoraxTheme.oxbloodRed)

                    Text("Tapez SUPPRIMER pour confirmer la mise à la Corbeille :")
                        .font(.caption2)
                        .foregroundStyle(MoraxTheme.textSecondary)

                    TextField("SUPPRIMER", text: $confirmationText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }
            }

            HStack {
                Spacer()
                Button("Annuler") {
                    stateService.isConfirmingTrash = false
                }
                .buttonStyle(.bordered)

                Button("Mettre à la Corbeille") {
                    stateService.executeSelectedTrash(
                        confirmDestructive: hasDestructive,
                        allowLargeBatch: isLargeBatch
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(MoraxTheme.oxbloodRed)
                .disabled(!isConfirmed)
            }
        }
        .padding(22)
        .frame(minWidth: 500)
        .background(MoraxTheme.surface)
    }

    private func confirmationRiskRow(color: Color, label: LocalizedStringKey, bytes: Int64) -> some View {
        HStack {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(.caption)
                .foregroundStyle(MoraxTheme.textSecondary)
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.caption.weight(.bold))
                .tabularFigures()
                .foregroundStyle(MoraxTheme.textPrimary)
        }
    }

    // MARK: - Helpers

    private func revealInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        let targets = existing.isEmpty ? [urls[0]] : Array(existing.prefix(10))
        NSWorkspace.shared.activateFileViewerSelecting(targets)
    }

    private func navigationItem(for tabID: String) -> GarageNavigationItem? {
        switch tabID {
        case "cleanup": return .cleanup
        case "storageMap": return .storageMap
        case "aiModels": return .aiModels
        case "apps": return .apps
        default: return nil
        }
    }
}

// MARK: - Row View

private struct SpaceSuggestionRow: View {
    let suggestion: SpaceSuggestion
    let onToggleSelection: () -> Void
    let onRevealInFinder: () -> Void
    let onOpenTab: (String) -> Void
    let onNativeCleanup: () -> Void
    let isNativeCleanupBusy: Bool

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 14) {
            if suggestion.canTrashDirectly {
                Button(action: onToggleSelection) {
                    Image(systemName: suggestion.isSelected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(suggestion.isSelected ? MoraxTheme.accent : MoraxTheme.textMuted)
                }
                .buttonStyle(.plain)
                .help("Sélectionner pour mise à la Corbeille")
            } else {
                Image(systemName: actionIcon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MoraxTheme.infoBlue)
                    .frame(width: 18)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(suggestion.source.color.opacity(0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: suggestion.source.iconName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(suggestion.source.color)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(suggestion.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(MoraxTheme.textPrimary)
                        .lineLimit(1)

                    riskBadge

                    Text(suggestion.source.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(suggestion.source.color.opacity(0.14))
                        .foregroundStyle(suggestion.source.color)
                        .clipShape(Capsule())
                }

                Text(suggestion.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(MoraxTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(suggestion.riskReason)
                    .font(.system(size: 10.5))
                    .foregroundStyle(MoraxTheme.textMuted)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(suggestion.formattedSize)
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundStyle(MoraxTheme.textPrimary)

                if suggestion.itemCount > 1 {
                    Text("\(suggestion.itemCount) éléments")
                        .font(.system(size: 10))
                        .foregroundStyle(MoraxTheme.textSecondary)
                }
            }

            HStack(spacing: 6) {
                if !suggestion.urls.isEmpty {
                    Button(action: onRevealInFinder) {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Révéler dans le Finder")
                }

                if case .nativeCleanup = suggestion.actionKind, suggestion.riskTier != .blocked {
                    Button(action: onNativeCleanup) {
                        Label("Nettoyer", systemImage: "terminal")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isNativeCleanupBusy)
                    .help("Lance la commande de l'outil (pas de Corbeille) et mesure l'espace libéré")
                } else if case .openInTab(let tabID) = suggestion.actionKind {
                    Button {
                        onOpenTab(tabID)
                    } label: {
                        Label("Gérer", systemImage: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(suggestion.source.color)
                    .controlSize(.small)
                } else if let tabID = suggestion.targetTabID {
                    Button {
                        onOpenTab(tabID)
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Ouvrir dans l'onglet dédié")
                } else if suggestion.actionKind == .revealInFinder {
                    Button(action: onRevealInFinder) {
                        Label("Finder", systemImage: "arrow.up.right.square")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .cleanGlassCard(cornerRadius: 14, hasHoverGlow: true, isHovered: isHovered)
        .contentShape(.rect)
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            if suggestion.canTrashDirectly {
                onToggleSelection()
            } else if case .openInTab(let tabID) = suggestion.actionKind {
                onOpenTab(tabID)
            } else if suggestion.actionKind == .revealInFinder {
                onRevealInFinder()
            }
        }
    }

    private var actionIcon: String {
        switch suggestion.actionKind {
        case .trashURLs: return "trash"
        case .openInTab: return "arrow.up.forward.app"
        case .revealInFinder: return "folder.badge.questionmark"
        case .nativeCleanup: return "terminal"
        }
    }

    private var riskBadge: some View {
        let (label, color): (String, Color) = {
            switch suggestion.riskTier {
            case .safe: return (String(localized: "Sûr"), MoraxTheme.successGreen)
            case .rebuildCost: return (String(localized: "À reconstruire"), MoraxTheme.warningAmber)
            case .destructive: return (String(localized: "Sensible"), MoraxTheme.oxbloodRed)
            case .blocked: return (String(localized: "Protégé"), MoraxTheme.textMuted)
            }
        }()

        return Text(label)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
