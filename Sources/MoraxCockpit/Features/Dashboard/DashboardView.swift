import SwiftUI
import MoraxCockpitKit

public struct DashboardView: View {
    @AppStorage("dashboard_show_cockpit_binnacle") private var showCockpitBinnacle: Bool = true
    // AppSettings saves the first-launch value of these keys; false only covers a read
    // before that, so an unconfigured provider never shows up as a card in error.
    @AppStorage(AppSettings.usageQuotasEnabledKey) private var isUsageQuotaCardOn: Bool = false
    @AppStorage(AppSettings.usageCockpitBaseURLKey) private var usageCockpitBaseURL: String = ""
    @AppStorage(AppSettings.higgsfieldMonitoringEnabledKey) private var showHiggsfieldGauge: Bool = false
    @AppStorage(AppSettings.metamuseMonitoringEnabledKey) private var showMetaMuseGauge: Bool = false
    @State private var usageQuotaService = UsageQuotaService.shared
    @State private var openAICostsService = OpenAICostsService.shared
    @State private var claudeRateLimits = ClaudeRateLimitService.shared
    @State private var anthropicCostsService = AnthropicCostsService.shared
    @State private var selectedDomainForDetails: AppCacheDomainMetrics? = nil
    
    public init() {}

    /// The optional quota server's card: on and with a server URL.
    private var showUsageQuotas: Bool {
        AppSettings.showsUsageQuotaCard(enabled: isUsageQuotaCardOn, baseURL: usageCockpitBaseURL)
    }
    
    public var body: some View {
        GeometryReader { proxy in
            let scaleMetrics = DashboardScaleMetrics(availableWidth: proxy.size.width)

            ScrollView {
                VStack(alignment: .leading, spacing: scaleMetrics.sectionSpacing) {
                    // 1. Cockpit Header Bar & Status
                    CockpitHeaderBar()

                    DiagnosticAttentionCard()
                    
                    // 2. Full Disk Access Banner (if not active)
                    FullDiskAccessObserver { hasFullDiskAccess, service in
                        if !hasFullDiskAccess {
                            FullDiskAccessBanner(permissionsService: service)
                        }
                    }
                    
                    // 3. Abonnement Claude (limites lues dans la ligne d'état de Claude Code, sur accord)
                    if claudeRateLimits.isInstalled {
                        ClaudeSubscriptionCard(snapshot: claudeRateLimits.snapshot)
                    }

                    // 3b. Compteurs Forfaits IA
                    if showUsageQuotas {
                        UsageQuotaCard()
                    }
                    
                    // 4. Compteurs DeepSeek API, OpenAI API, Anthropic API, Muse Code (Meta) & Higgsfield AI sur la même ligne
                    let paidSpends = PaidSpendLineup.resolve(
                        cockpitSpends: showUsageQuotas ? (usageQuotaService.cachedSnapshot?.paidApiMonthToDate ?? []) : nil,
                        billedOpenAI: openAICostsService.spend,
                        billedAnthropic: anthropicCostsService.spend
                    )
                    let showPaidSpends = !paidSpends.isEmpty
                    let showMetaMuse = showMetaMuseGauge
                    let showHiggsfield = showHiggsfieldGauge

                    if showPaidSpends || showMetaMuse || showHiggsfield {
                        BalancedGrid(minItemWidth: scaleMetrics.creditCardMinWidth, spacing: scaleMetrics.gridSpacing) {
                            if showPaidSpends {
                                ForEach(paidSpends) { spend in
                                    PaidSpendCard(spend: spend)
                                }
                            }

                            if showMetaMuse {
                                MetaMuseCreditCard()
                            }

                            if showHiggsfield {
                                HiggsfieldCreditCard()
                            }
                        }
                    }
                    
                    // 5. PANORAMIC INSTRUMENT BINNACLE (Hero Pod: CPU, RAM, Swap, GPU, Puissance, Buffer)
                    if showCockpitBinnacle {
                        PanoramicInstrumentBinnacle()
                            .transition(.asymmetric(
                                insertion: .opacity.combined(with: .move(edge: .top)),
                                removal: .opacity.combined(with: .scale(scale: 0.98))
                            ))
                    }
                    
                    // 5. Secondary Telemetry Deck: Live Network, Top CPU Apps & Top RAM Apps
                    LiveSecondaryDeckSection()

                    // 6. Application, Browser & System Cache Gauges Card
                    AppAndSystemCacheCard(
                        onInspectDomain: { domain in
                            selectedDomainForDetails = domain
                        }
                    )
                }
                .padding(.horizontal, scaleMetrics.outerHorizontalPadding)
                .padding(.vertical, scaleMetrics.outerVerticalPadding)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .environment(\.dashboardScale, scaleMetrics)
        }
        .background(CleanMyMacBackground())
        .sheet(item: $selectedDomainForDetails, content: CacheBreakdownDetailSheet.init)
        // The lease is reference-counted: a rebuilt instance can appear before the old
        // one disappears, and the demand must survive that swap.
        .onAppear { DashboardTelemetryLease.shared.hold(feeds: telemetryFeeds) }
        .onDisappear { DashboardTelemetryLease.shared.drop() }
        .onChange(of: showUsageQuotas) { _, _ in DashboardTelemetryLease.shared.update(feeds: telemetryFeeds) }
        .onChange(of: showHiggsfieldGauge) { _, _ in DashboardTelemetryLease.shared.update(feeds: telemetryFeeds) }
    }

    private var telemetryFeeds: Set<TelemetryFeed> {
        DashboardTelemetryDemand.feeds(showUsageQuotas: showUsageQuotas, showHiggsfield: showHiggsfieldGauge)
    }
}

// MARK: - Layout Metrics
enum DashboardLayout {
    static let gridSpacing: CGFloat = 12
    /// Paid API / credit cards: dial pod (112) + metadata column.
    static let creditCardMinWidth: CGFloat = 270
    static let telemetryCardMinWidth: CGFloat = 230
    static let dialPodMinWidth: CGFloat = 132
    /// Largest diameter a hero dial may take, whatever the column width.
    static let dialMaxDiameter: CGFloat = 140
}

// MARK: - Secondary Telemetry Deck Section
private struct LiveSecondaryDeckSection: View {
    @State private var networkMetrics = NetworkMetricsService.shared
    @State private var processMetrics = ProcessMetricsService.shared
    @Environment(\.dashboardScale) private var scaleMetrics
    
    var body: some View {
        BalancedGrid(minItemWidth: scaleMetrics.telemetryCardMinWidth, spacing: scaleMetrics.gridSpacing) {
            NetworkTelemetryCard(snapshot: networkMetrics.currentSnapshot)
            TopCpuAppsCard(snapshot: processMetrics.currentSnapshot)
            TopGpuAppsCard(snapshot: processMetrics.currentSnapshot)
            TopRamAppsCard(snapshot: processMetrics.currentSnapshot)
        }
    }
}

// MARK: - Cockpit Header Bar
private struct CockpitHeaderBar: View {
    private var settings = AppSettings.shared
    @State private var isRefreshing = false
    @State private var isBoosting = false
    @State private var purgeModel = ClaudeSpacePurgeModel.shared
    @State private var feedbackMessage: String? = nil
    @State private var feedbackColor: Color = MoraxTheme.warningAmber
    @Environment(\.dashboardScale) private var scaleMetrics

    /// How long the Mode Vibe result banner stays before it clears itself.
    private static let feedbackDisplayNanoseconds: UInt64 = 6_000_000_000

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow

            // Temporary feedback banner on action result
            if let feedback = feedbackMessage {
                feedbackBanner(feedback)
            }
        }
    }

    @ViewBuilder
    private var headerRow: some View {
        if scaleMetrics.availableWidth < 600 {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    titleCluster
                    Spacer(minLength: 6)
                    refreshButton
                }
                HStack(spacing: scaleMetrics.isVeryCompact ? 4 : 5) {
                    TelemetryStatusPill()
                    vibeButton
                    ClaudePurgeHeaderButton()
                        .disabled(isBoosting)
                    miniCockpitButton
                    UptimePill()
                    Spacer(minLength: 0)
                }
            }
        } else {
            HStack(alignment: .center, spacing: scaleMetrics.scaled(10, min: 6)) {
                titleCluster
                Spacer(minLength: 6)
                HStack(spacing: scaleMetrics.isCompact ? 5 : 7) {
                    TelemetryStatusPill()
                    vibeButton
                    ClaudePurgeHeaderButton()
                        .disabled(isBoosting)
                    miniCockpitButton
                    UptimePill()
                    refreshButton
                }
            }
        }
    }

    private var titleCluster: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: scaleMetrics.isCompact ? 5 : 7) {
                Text("TABLEAU DE BORD")
                    .font(.system(size: scaleMetrics.fontSize(16, min: 12.5), weight: .black, design: .rounded))
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text("TÉLÉMÉTRIE")
                    .font(.system(size: scaleMetrics.fontSize(9.5, min: 8), weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .padding(.horizontal, scaleMetrics.isCompact ? 5 : 6)
                    .padding(.vertical, 2)
                    .background(
                        LinearGradient(
                            colors: [MoraxTheme.electricCyan.opacity(0.22), MoraxTheme.neonViolet.opacity(0.18)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .foregroundStyle(MoraxTheme.electricBlue)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(MoraxTheme.electricBlue.opacity(0.35), lineWidth: 1)
                    )
                    .clipShape(.rect(cornerRadius: 4))
            }

            Text(subtitleText)
                .font(.system(size: scaleMetrics.fontSize(11, min: 9.5), weight: .medium))
                .foregroundStyle(MoraxTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var subtitleText: String {
        if scaleMetrics.availableWidth >= 880 {
            return String(localized: "Télémétrie système en temps réel & diagnostic de performance")
        } else if scaleMetrics.availableWidth >= 660 {
            return String(localized: "Télémétrie système en temps réel")
        } else {
            return String(localized: "Télémétrie temps réel")
        }
    }

    private var miniCockpitButton: some View {
        let hPad: CGFloat = scaleMetrics.isVeryCompact ? 5 : (scaleMetrics.isCompact ? 6.5 : 9)
        let vPad: CGFloat = scaleMetrics.isCompact ? 4 : 5

        return Button(action: {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                let newState = !settings.miniCockpitEnabled
                settings.miniCockpitEnabled = newState
                if newState {
                    MiniCockpitWindowController.shared.showMiniCockpit(onOpenMainWindow: {
                        MainWindowOpener.shared.open()
                    })
                } else {
                    MiniCockpitWindowController.shared.hideMiniCockpit()
                }
            }
        }) {
            HStack(spacing: scaleMetrics.isCompact ? 3.5 : 5) {
                Image(systemName: settings.miniCockpitEnabled ? "macwindow.on.rectangle" : "macwindow")
                    .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .bold))

                Text(miniCockpitLabel)
                    .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(settings.miniCockpitEnabled ? MoraxTheme.electricCyan : MoraxTheme.textSecondary)
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background(settings.miniCockpitEnabled ? MoraxTheme.electricCyan.opacity(0.16) : MoraxTheme.surfaceSubtle.opacity(0.6))
            .overlay(
                Capsule()
                    .stroke(settings.miniCockpitEnabled ? MoraxTheme.electricCyan.opacity(0.45) : MoraxTheme.border.opacity(0.6), lineWidth: 1)
            )
            .clipShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(settings.miniCockpitEnabled ? String(localized: "Masquer le Mini Cockpit (HUD Always-On flottant)") : String(localized: "Activer le Mini Cockpit (HUD Always-On flottant)"))
    }

    private var miniCockpitLabel: String {
        if scaleMetrics.availableWidth >= 860 {
            return settings.miniCockpitEnabled ? String(localized: "Mini Cockpit (Actif)") : String(localized: "Mini Cockpit")
        } else {
            return "HUD"
        }
    }

    private var refreshButton: some View {
        Button(action: {
            isRefreshing = true
            Task {
                await CacheTelemetryService.shared.refreshCacheTelemetry(force: true)
                await ProcessMetricsService.shared.refreshNow()
                await HiggsfieldCreditService.shared.refresh()
                await UsageQuotaService.shared.refresh()
                await ClaudeRateLimitService.shared.refresh()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                isRefreshing = false
            }
        }) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: scaleMetrics.fontSize(11, min: 9.5), weight: .bold))
                .foregroundStyle(MoraxTheme.textPrimary)
                .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                .animation(isRefreshing ? .linear(duration: 0.6) : .default, value: isRefreshing)
                .padding(scaleMetrics.isCompact ? 5 : 6)
                .background(MoraxTheme.surfaceSubtle.opacity(0.7))
                .overlay(
                    Circle()
                        .stroke(MoraxTheme.border.opacity(0.7), lineWidth: 1)
                )
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Rafraîchir les métriques")
    }

    private var vibeButton: some View {
        let hPad: CGFloat = scaleMetrics.isVeryCompact ? 5 : (scaleMetrics.isCompact ? 6.5 : 9)
        let vPad: CGFloat = scaleMetrics.isCompact ? 4 : 5

        return Button(action: runVibeBoost) {
            HStack(spacing: scaleMetrics.isCompact ? 3.5 : 5) {
                if isBoosting {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .bold))
                }

                Text(vibeLabel)
                    .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(MoraxTheme.warningAmber)
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background(MoraxTheme.warningAmber.opacity(0.16))
            .overlay(
                Capsule()
                    .stroke(MoraxTheme.warningAmber.opacity(0.45), lineWidth: 1)
            )
            .clipShape(.capsule)
        }
        .buttonStyle(.plain)
        .help("Optimise le système pour le Vibe Coding : ferme les simulateurs, tue les démons git fsmonitor et les processus orphelins")
        .disabled(isBoosting || purgeModel.phase == .purging)
    }

    private var vibeLabel: String {
        if scaleMetrics.availableWidth >= 980 {
            return isBoosting ? String(localized: "Boost en cours...") : String(localized: "Mode Vibe Coding")
        } else if scaleMetrics.availableWidth >= 660 {
            return isBoosting ? String(localized: "Boost...") : String(localized: "Mode Vibe")
        } else {
            return "Vibe"
        }
    }

    private func runVibeBoost() {
        guard !isBoosting else { return }
        isBoosting = true
        Task {
            let result = await VibeCodingBoostService.shared.boostSystem()
            let boostMessage = String(localized: "⚡ Vibe Coding : \(result.summary)")
            await MainActor.run {
                isBoosting = false
                feedbackColor = MoraxTheme.warningAmber
                withAnimation {
                    feedbackMessage = boostMessage
                }
            }
            try? await Task.sleep(nanoseconds: Self.feedbackDisplayNanoseconds)
            await MainActor.run {
                withAnimation {
                    if feedbackMessage == boostMessage {
                        feedbackMessage = nil
                    }
                }
            }
        }
    }

    private func feedbackBanner(_ feedback: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: feedback.contains("⚡") ? "bolt.fill" : "sparkles")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(feedbackColor)

            Text(feedback)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(MoraxTheme.textPrimary)
                .lineLimit(2)

            Spacer()

            Button {
                withAnimation {
                    feedbackMessage = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(MoraxTheme.textMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(feedbackColor.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(feedbackColor.opacity(0.3), lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: 6))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

/// Header readouts that follow each telemetry sample live in their own views, so a
/// sample only re-renders these pills instead of the whole header bar.
private struct TelemetryStatusPill: View {
    @State private var metrics = SystemMetricsService.shared
    @Environment(\.dashboardScale) private var scaleMetrics
    
    private var snapshot: SystemSnapshot {
        metrics.currentSnapshot
    }
    
    var body: some View {
        let hPad: CGFloat = scaleMetrics.isVeryCompact ? 5 : (scaleMetrics.isCompact ? 6.5 : 9)
        let vPad: CGFloat = scaleMetrics.isCompact ? 4 : 5

        HStack(spacing: scaleMetrics.isCompact ? 4 : 5) {
            Circle()
                .fill(telemetryBadgeColor(for: snapshot.status))
                .frame(width: 6.5, height: 6.5)
                .shadow(color: telemetryBadgeColor(for: snapshot.status).opacity(0.8), radius: 3)
            
            Text(scaleMetrics.availableWidth >= 820 ? snapshot.status.statusLabel.uppercased() : shortStatusLabel(for: snapshot.status))
                .font(.system(size: scaleMetrics.fontSize(9.5, min: 8), weight: .bold, design: .rounded))
                .lineLimit(1)
                .foregroundStyle(MoraxTheme.textPrimary)
        }
        .padding(.horizontal, hPad)
        .padding(.vertical, vPad)
        .background(MoraxTheme.surfaceSubtle.opacity(0.6))
        .overlay(
            Capsule()
                .stroke(telemetryBadgeColor(for: snapshot.status).opacity(0.35), lineWidth: 1)
        )
        .clipShape(.capsule)
        .help(snapshot.status.description)
    }
    
    private func shortStatusLabel(for status: TelemetryStatus) -> String {
        switch status {
        case .live: return "LIVE"
        case .fallback: return String(localized: "RELAIS")
        case .unavailable: return "OFF"
        case .error: return "ERR"
        }
    }
    
    private func telemetryBadgeColor(for status: TelemetryStatus) -> Color {
        switch status {
        case .live: return MoraxTheme.successGreen
        case .fallback: return MoraxTheme.warningAmber
        case .unavailable: return MoraxTheme.textMuted
        case .error: return MoraxTheme.neonRose
        }
    }
}

private struct UptimePill: View {
    @State private var metrics = SystemMetricsService.shared
    @Environment(\.dashboardScale) private var scaleMetrics
    
    var body: some View {
        let hPad: CGFloat = scaleMetrics.isVeryCompact ? 5 : (scaleMetrics.isCompact ? 6 : 8)
        let vPad: CGFloat = scaleMetrics.isCompact ? 4 : 5

        HStack(spacing: 4) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: scaleMetrics.fontSize(9, min: 7.5)))
                .foregroundStyle(MoraxTheme.textSecondary)
            
            Text(metrics.currentSnapshot.uptimeFormatted)
                .font(.system(size: scaleMetrics.fontSize(9.5, min: 8), weight: .semibold, design: .monospaced))
                .foregroundStyle(MoraxTheme.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, hPad)
        .padding(.vertical, vPad)
        .background(MoraxTheme.surfaceSubtle.opacity(0.6))
        .overlay(
            Capsule()
                .stroke(MoraxTheme.border.opacity(0.6), lineWidth: 1)
        )
        .clipShape(.capsule)
        .help("Temps d'activité système")
    }
}

// MARK: - Full Disk Access Banner
private struct FullDiskAccessBanner: View {
    var permissionsService: PermissionsService
    @Environment(\.dashboardScale) private var scaleMetrics
    
    var body: some View {
        HStack(spacing: scaleMetrics.scaled(12, min: 8)) {
            ZStack {
                Circle()
                    .fill(MoraxTheme.warningAmber.opacity(0.18))
                    .frame(width: scaleMetrics.scaled(32, min: 26), height: scaleMetrics.scaled(32, min: 26))
                Image(systemName: "lock.shield")
                    .font(.system(size: scaleMetrics.fontSize(15, min: 12), weight: .bold))
                    .foregroundStyle(MoraxTheme.warningAmber)
            }
            
            VStack(alignment: .leading, spacing: 2) {
                Text("Accès complet au disque requis")
                    .font(.system(size: scaleMetrics.fontSize(12.5, min: 11), weight: .bold, design: .rounded))
                    .foregroundStyle(MoraxTheme.textPrimary)
                Text("Activez l'accès complet au disque dans les Réglages Système pour permettre l'analyse complète des caches pros et agents de lancement.")
                    .font(.system(size: scaleMetrics.fontSize(11, min: 9.5)))
                    .foregroundStyle(MoraxTheme.textSecondary)
            }
            
            Spacer(minLength: 6)
            
            Button(action: {
                permissionsService.openAllFilesSettings()
            }) {
                Text("Configurer...")
                    .font(.system(size: scaleMetrics.fontSize(11.5, min: 10), weight: .bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, scaleMetrics.scaled(12, min: 9))
                    .padding(.vertical, scaleMetrics.scaled(6, min: 4))
                    .background(MoraxTheme.warningAmber)
                    .clipShape(.capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(scaleMetrics.cardPadding)
        .background(MoraxTheme.surfaceSubtle.opacity(0.6))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(MoraxTheme.warningAmber.opacity(0.4), lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: 12))
    }
}

// MARK: - PANORAMIC INSTRUMENT BINNACLE
private struct PanoramicInstrumentBinnacle: View {
    @State private var metrics = SystemMetricsService.shared
    var style: CockpitGaugeStyle = .standard
    @State private var isHovered = false
    @AppStorage(AppSettings.diskBufferTargetGBKey) private var diskBufferTargetGB: Double = AppSettings.defaultDiskBufferTargetGB
    @State private var showBufferSettingsPopover = false
    @State private var bufferDraftText = ""
    @Environment(\.dashboardScale) private var scaleMetrics
    
    private var snapshot: SystemSnapshot {
        metrics.currentSnapshot
    }
    
    // RAM calculations
    private var ramUsedGB: Double {
        snapshot.memory.usedGB
    }
    private var ramTotalGB: Double {
        max(1.0, snapshot.memory.totalGB)
    }
    
    // Swap calculations
    private var swapUsedGB: Double {
        snapshot.memory.swapUsedGB
    }
    private var swapTotalGB: Double {
        max(4.0, ceil(Double(snapshot.memory.swapTotalBytes) / (1024.0 * 1024.0 * 1024.0)))
    }
    
    // Primary Disk Volume calculations (configurable Headroom Target)
    private var primaryVolume: DiskVolumeInfo? {
        snapshot.diskVolumes.first(where: { !$0.isRemovable }) ?? snapshot.diskVolumes.first
    }
    private var targetFreeBufferGB: Double {
        AppSettings.clampedDiskBufferTargetGB(diskBufferTargetGB)
    }
    private var primaryVolumeFreeGB: Double {
        guard let vol = primaryVolume else { return 0 }
        return Double(vol.freeBytes) / (1024.0 * 1024.0 * 1024.0)
    }
    private var bufferDeficitGB: Double {
        max(0.0, min(targetFreeBufferGB, targetFreeBufferGB - primaryVolumeFreeGB))
    }
    
    // Gauge Configurations
    private var cpuConfig: AutomotiveGaugeConfig {
        AutomotiveGaugeConfig(
            title: String(localized: "Charge CPU"),
            unit: "%",
            minValue: 0,
            maxValue: 100,
            warningThreshold: 70,
            criticalThreshold: 90,
            majorTicksCount: 4,
            minorTicksPerInterval: 3,
            displayDecimals: 1
        )
    }
    
    private var ramConfig: AutomotiveGaugeConfig {
        AutomotiveGaugeConfig(
            title: String(localized: "Mémoire Vive"),
            unit: "GB",
            minValue: 0,
            maxValue: ramTotalGB,
            warningThreshold: ramTotalGB * 0.80,
            criticalThreshold: ramTotalGB * 0.90,
            majorTicksCount: 4,
            minorTicksPerInterval: 3,
            displayDecimals: 1
        )
    }
    
    private var swapConfig: AutomotiveGaugeConfig {
        AutomotiveGaugeConfig(
            title: String(localized: "Signal Swap"),
            unit: "GB",
            minValue: 0,
            maxValue: swapTotalGB,
            warningThreshold: 1.0,
            criticalThreshold: 2.0,
            majorTicksCount: 4,
            minorTicksPerInterval: 3,
            displayDecimals: 2
        )
    }
    
    private var gpuConfig: AutomotiveGaugeConfig {
        AutomotiveGaugeConfig(
            title: String(localized: "Charge GPU"),
            unit: "%",
            minValue: 0,
            maxValue: 100,
            warningThreshold: 70,
            criticalThreshold: 90,
            majorTicksCount: 4,
            minorTicksPerInterval: 3,
            displayDecimals: 1
        )
    }
    
    private var gpuStatusBadge: String {
        let pct = snapshot.gpuUsage * 100
        if pct >= 90 {
            return "Max Load"
        } else if pct >= 70 {
            return "High Load"
        } else {
            return "Normal"
        }
    }
    
    private func formatFrequency(_ mhz: Double) -> String {
        GaugeFormatting.frequency(mhz: mhz)
    }
    
    private var hardware: HardwareProfile { HardwareProfile.current }

    private var gpuFooterLeft: String {
        if let freq = snapshot.gpuFreqMHz {
            return String(localized: "Fréq. \(formatFrequency(freq))")
        }
        if snapshot.isMacmonActive || snapshot.hasGpuUsage {
            return hardware.shortCPUName
        }
        return hardware.isIntel ? hardware.shortCPUName : "Standby"
    }

    private var gpuFooterRight: String {
        if snapshot.gpuPower > 0 {
            return String(format: "%.1f W", snapshot.gpuPower)
        }
        if let temp = snapshot.gpuTemp {
            return AppSettings.shared.formattedTemperature(celsius: temp) ?? String(format: "%.0f°C", temp)
        }
        if snapshot.isMacmonActive || snapshot.hasPowerMetrics {
            return String(localized: "Nominal")
        }
        return String(localized: "Natif")
    }

    private var gpuSubtitle: String {
        if let freq = snapshot.gpuFreqMHz {
            if snapshot.gpuPower > 0 {
                return "\(formatFrequency(freq)) • \(String(format: "%.1f W", snapshot.gpuPower))"
            } else {
                return String(localized: "Fréq. \(formatFrequency(freq))")
            }
        } else if snapshot.gpuPower > 0 {
            return String(format: "%.1f W GPU", snapshot.gpuPower)
        } else {
            if snapshot.isMacmonActive || snapshot.hasGpuUsage {
                return hardware.isIntel ? "GPU \(hardware.modelIdentifier)" : "Apple Silicon GPU"
            }
            return hardware.isIntel ? "GPU \(hardware.modelIdentifier)" : String(localized: "Indisponible")
        }
    }
    
    private var powerConfig: AutomotiveGaugeConfig {
        AutomotiveGaugeConfig(
            title: String(localized: "Puissance"),
            unit: "W",
            minValue: 0,
            maxValue: 100,
            warningThreshold: 45,
            criticalThreshold: 75,
            majorTicksCount: 4,
            minorTicksPerInterval: 3,
            displayDecimals: 1
        )
    }
    
    private var storageConfig: AutomotiveGaugeConfig {
        let target = targetFreeBufferGB
        return AutomotiveGaugeConfig(
            title: String(localized: "Déficit Buffer"),
            unit: "GB",
            minValue: 0,
            maxValue: target,
            warningThreshold: target * 0.5,
            criticalThreshold: target * 0.75,
            majorTicksCount: 4,
            minorTicksPerInterval: 4,
            displayDecimals: 1,
            isInverted: false
        )
    }
    
    var body: some View {
        VStack(spacing: scaleMetrics.scaled(12, min: 8)) {
            // Canopy Header
            HStack {
                HStack(spacing: scaleMetrics.scaled(8, min: 5)) {
                    ZStack {
                        Circle()
                            .fill(Color(hex: "#38BDF8").opacity(0.20))
                            .frame(width: scaleMetrics.scaled(22, min: 18), height: scaleMetrics.scaled(22, min: 18))
                        Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                            .font(.system(size: scaleMetrics.fontSize(11, min: 9), weight: .bold))
                            .foregroundStyle(Color(hex: "#38BDF8"))
                    }
                    
                    Text("INSTRUMENTS PRINCIPAUX")
                        .font(.system(size: scaleMetrics.fontSize(11, min: 9.5), weight: .bold, design: .rounded))
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)
                }
                
                Spacer(minLength: 6)
                
                // Live Hardware Badges (Temp & Fans)
                HStack(spacing: scaleMetrics.scaled(10, min: 6)) {
                    if let temp = snapshot.cpuTemp {
                        HStack(spacing: 4) {
                            Image(systemName: "thermometer.medium")
                                .font(.system(size: scaleMetrics.fontSize(10, min: 8.5)))
                                .foregroundStyle(temp > 80 ? MoraxTheme.neonRose : Color(hex: "#38BDF8"))
                            Text(AppSettings.shared.formattedTemperature(celsius: temp) ?? String(format: "%.1f°C", temp))
                                .font(.system(size: scaleMetrics.fontSize(11, min: 9.5), weight: .bold, design: .monospaced))
                                .foregroundStyle(MoraxTheme.textPrimary)
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, scaleMetrics.scaled(8, min: 6))
                        .padding(.vertical, 3)
                        .background(MoraxTheme.surfaceSubtle.opacity(0.6))
                        .clipShape(.capsule)
                    }
                    
                    if let fan = snapshot.fanSpeedRPM {
                        HStack(spacing: 4) {
                            Image(systemName: "fan.fill")
                                .font(.system(size: scaleMetrics.fontSize(10, min: 8.5)))
                                .foregroundStyle(Color(hex: "#FF2E93"))
                            Text("\(fan) RPM")
                                .font(.system(size: scaleMetrics.fontSize(11, min: 9.5), weight: .bold, design: .monospaced))
                                .foregroundStyle(MoraxTheme.textPrimary)
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, scaleMetrics.scaled(8, min: 6))
                        .padding(.vertical, 3)
                        .background(MoraxTheme.surfaceSubtle.opacity(0.6))
                        .clipShape(.capsule)
                    }
                }
            }
            .padding(.horizontal, scaleMetrics.scaled(16, min: 10))
            .padding(.top, scaleMetrics.scaled(14, min: 10))
            
            Divider()
                .overlay(MoraxTheme.border.opacity(0.6))
                .padding(.horizontal, scaleMetrics.scaled(14, min: 10))
            
            // RESPONSIVE HERO GAUGES: 6 across when wide, then 3 + 3, 2 + 2 + 2…
            BalancedGrid(
                minItemWidth: scaleMetrics.dialPodMinWidth,
                maxColumns: 6,
                spacing: scaleMetrics.dialGridSpacing
            ) {
                dialCards
            }
            .padding(.horizontal, scaleMetrics.scaled(14, min: 8))
            .padding(.bottom, scaleMetrics.scaled(14, min: 8))
        }
        .cleanGlassCard(cornerRadius: 16, isHovered: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    @ViewBuilder
    private var dialCards: some View {
        // DIAL 1: CPU SPEEDO (Neon Rose / Magenta)
        DialPodCard(
            title: "CPU SPEEDO",
            gradientColors: [Color(hex: "#FF2E93"), Color(hex: "#FF758C")],
            footerLeft: "E: \(String(format: "%.0f%%", snapshot.eCpuUsage * 100))",
            footerRight: "P: \(String(format: "%.0f%%", snapshot.pCpuUsage * 100))"
        ) {
            AutomotiveGauge(
                value: snapshot.cpuUsage * 100,
                config: cpuConfig,
                style: style,
                subtitle: snapshot.coreLayoutLabel
            )
        }
        
        // DIAL 2: UNIFIED RAM (Purple / Indigo)
        DialPodCard(
            title: String(localized: "RAM UNIFIÉE"),
            gradientColors: [Color(hex: "#A855F7"), Color(hex: "#6366F1")],
            footerLeft: String(localized: "Dispo \(snapshot.memory.formattedAvailable)"),
            footerRight: "Comp \(snapshot.memory.formattedCompressed)"
        ) {
            AutomotiveGauge(
                value: ramUsedGB,
                config: ramConfig,
                style: style,
                subtitle: "\(snapshot.memory.formattedUsed) / \(snapshot.memory.formattedTotal)"
            )
            .help("""
            Décomposition canonique (Moniteur d'activité) :
            • Mémoire utilisée (RAM physique) : \(snapshot.memory.formattedUsed) / \(snapshot.memory.formattedTotal)
            • Mémoire disponible (réutilisable) : \(snapshot.memory.formattedAvailable)
            • Mémoire compressée : \(snapshot.memory.formattedCompressed)
            • Fichiers en cache (inactive) : \(snapshot.memory.formattedCachedFiles)
            • Mémoire libre : \(snapshot.memory.formattedFree)
            • Swap utilisé : \(snapshot.memory.formattedSwapUsed)
            • Source : \(snapshot.memory.source)
            """)
        }
        
        // DIAL 3: SWAP VM & RESOLVE SIGNAL (Indigo / Fuchsia)
        DialPodCard(
            title: "SWAP SIGNAL",
            gradientColors: snapshot.isSwapHigh ? [Color(hex: "#EF4444"), Color(hex: "#DC2626")] : [Color(hex: "#6366F1"), Color(hex: "#EC4899")],
            footerLeft: snapshot.isSwapHigh ? String(localized: "Élevé") : (snapshot.swapUsed == 0 ? String(localized: "Inactif") : String(localized: "Nominal")),
            footerRight: String(localized: "\(snapshot.memory.formattedSwapUsed) actif")
        ) {
            AutomotiveGauge(
                value: swapUsedGB,
                config: swapConfig,
                style: style,
                subtitle: snapshot.swapUsed == 0 ? String(localized: "0 B (OPTIMAL)") : String(localized: "\(snapshot.memory.formattedSwapUsed) ACTIF")
            )
        }
        
        // DIAL 4: GPU LOAD & FREQUENCY (Cyan / Sky Blue)
        DialPodCard(
            title: String(localized: "CHARGE GPU"),
            gradientColors: [Color(hex: "#00E5FF"), Color(hex: "#38BDF8")],
            footerLeft: gpuFooterLeft,
            footerRight: gpuFooterRight
        ) {
            if snapshot.isMacmonActive || snapshot.hasGpuUsage || hardware.isIntel {
                AutomotiveGauge(
                    value: snapshot.gpuUsage * 100,
                    config: gpuConfig,
                    style: style,
                    subtitle: gpuSubtitle,
                    statusBadge: gpuStatusBadge
                )
            } else {
                UnavailableGaugePlaceholder(
                    title: String(localized: "Charge GPU"),
                    reason: String(localized: "Indisponible"),
                    iconName: "display",
                    style: style
                )
            }
        }
        
        // DIAL 5: SYSTEM POWER & THERMALS (Coral / Rose)
        let hasPower = snapshot.isMacmonActive || snapshot.hasPowerMetrics
        DialPodCard(
            title: String(localized: "PUISSANCE"),
            gradientColors: [Color(hex: "#FB923C"), Color(hex: "#F43F5E")],
            footerLeft: hasPower ? "CPU: \(String(format: "%.1fW", snapshot.cpuPower))" : "Standby",
            footerRight: hasPower ? "GPU: \(String(format: "%.1fW", snapshot.gpuPower))" : String(localized: "Natif")
        ) {
            if hasPower {
                AutomotiveGauge(
                    value: snapshot.systemPower,
                    config: powerConfig,
                    style: style,
                    subtitle: String(localized: "\(String(format: "%.1f", snapshot.systemPower)) W SYSTÈME")
                )
            } else {
                UnavailableGaugePlaceholder(
                    title: String(localized: "Puissance"),
                    reason: hardware.isIntel ? String(localized: "Non mesurée sur Intel") : String(localized: "Indisponible"),
                    iconName: "bolt.slash",
                    style: style
                )
            }
        }
        
        // DIAL 6: CONFIGURABLE BUFFER HEADROOM (Cyan / Azure Blue)
        let targetGB = targetFreeBufferGB
        let targetLabel = String(format: "%.0f", targetGB)
        let isBufferTargetMet = bufferDeficitGB == 0
        let warningDeficit = targetGB * 0.5
        let criticalDeficit = targetGB * 0.75
        let bufferColors: [Color] = {
            if bufferDeficitGB == 0 {
                return [Color(hex: "#00E5FF"), Color(hex: "#3B82F6")]
            } else if bufferDeficitGB < warningDeficit {
                return [Color(hex: "#00E5FF"), Color(hex: "#6366F1")]
            } else if bufferDeficitGB < criticalDeficit {
                return [Color(hex: "#F59E0B"), Color(hex: "#F43F5E")]
            } else {
                return [Color(hex: "#EF4444"), Color(hex: "#991B1B")]
            }
        }()
        
        DialPodCard(
            title: "BUFFER \(targetLabel) GB",
            gradientColors: bufferColors,
            footerLeft: primaryVolume?.name ?? "Macintosh HD",
            footerRight: isBufferTargetMet ? "\(targetLabel)/\(targetLabel) GB OK" : "\(String(format: "%.1f", primaryVolumeFreeGB))/\(targetLabel) GB",
            headerAccessory: {
                Button {
                    bufferDraftText = targetLabel
                    showBufferSettingsPopover.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .padding(3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Configurer le seuil du buffer disque (Go)")
                .popover(isPresented: $showBufferSettingsPopover, arrowEdge: .bottom) {
                    bufferTargetPopover
                }
            }
        ) {
            let subtitleText: String = {
                if isBufferTargetMet {
                    return String(localized: "\(ByteCountFormatter.string(fromByteCount: primaryVolume?.freeBytes ?? 0, countStyle: .file)) LIBRE")
                } else {
                    return String(localized: "\(String(format: "%.1f", primaryVolumeFreeGB)) / \(String(format: "%.0f", targetGB)) GB DISPO")
                }
            }()
            
            AutomotiveGauge(
                value: bufferDeficitGB,
                config: storageConfig,
                style: style,
                subtitle: subtitleText
            )
        }
    }

    private func commitBufferTarget(_ value: Double) {
        let clamped = AppSettings.clampedDiskBufferTargetGB(value)
        diskBufferTargetGB = clamped
        AppSettings.shared.diskBufferTargetGB = clamped
        bufferDraftText = String(format: "%.0f", clamped)
    }

    private func commitBufferDraftText() {
        let normalized = bufferDraftText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if let parsed = Double(normalized) {
            commitBufferTarget(parsed)
        } else {
            bufferDraftText = String(format: "%.0f", targetFreeBufferGB)
        }
    }

    private var bufferTargetPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Buffer de sûreté disque")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(MoraxTheme.textPrimary)
                Text("Espace libre cible à conserver sur le volume principal.")
                    .font(.system(size: 11))
                    .foregroundStyle(MoraxTheme.textSecondary)
            }

            HStack(spacing: 8) {
                TextField("Go", text: $bufferDraftText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .frame(width: 76)
                    .onSubmit {
                        commitBufferDraftText()
                    }
                Text("Go")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MoraxTheme.textSecondary)

                Stepper(
                    "",
                    value: Binding(
                        get: { targetFreeBufferGB },
                        set: { commitBufferTarget($0) }
                    ),
                    in: AppSettings.minDiskBufferTargetGB...AppSettings.maxDiskBufferTargetGB,
                    step: 10
                )
                .labelsHidden()

                Spacer()

                Button("Appliquer") {
                    commitBufferDraftText()
                    showBufferSettingsPopover = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                ForEach([50, 100, 150, 200, 300, 500], id: \.self) { preset in
                    let isSelected = Int(targetFreeBufferGB) == preset
                    Button("\(preset) Go") {
                        commitBufferTarget(Double(preset))
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isSelected ? MoraxTheme.infoBlue.opacity(0.20) : MoraxTheme.surfaceSubtle)
                    .foregroundStyle(isSelected ? MoraxTheme.infoBlue : MoraxTheme.textSecondary)
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isSelected ? MoraxTheme.infoBlue.opacity(0.6) : MoraxTheme.border, lineWidth: 1)
                    )
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

// MARK: - Dial Pod Container Card
private struct DialPodCard<Content: View, HeaderAccessory: View>: View {
    let title: String
    let gradientColors: [Color]
    let footerLeft: String
    let footerRight: String
    let headerAccessory: HeaderAccessory
    let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dashboardScale) private var scaleMetrics
    
    init(
        title: String,
        gradientColors: [Color],
        footerLeft: String,
        footerRight: String,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.gradientColors = gradientColors
        self.footerLeft = footerLeft
        self.footerRight = footerRight
        self.headerAccessory = headerAccessory()
        self.content = content()
    }
    
    private var highContrastGradientColors: [Color] {
        if title.contains("CPU") {
            return [Color(hex: "#BE123C"), Color(hex: "#E11D48")]
        } else if title.contains("RAM") {
            return [Color(hex: "#7E22CE"), Color(hex: "#6D28D9")]
        } else if title.contains("SWAP") {
            return footerLeft == String(localized: "Élevé") ? [Color(hex: "#DC2626"), Color(hex: "#991B1B")] : [Color(hex: "#4338CA"), Color(hex: "#BE185D")]
        } else if title.contains("GPU") {
            return [Color(hex: "#0369A1"), Color(hex: "#0284C7")]
        } else if title.contains(String(localized: "PUISSANCE")) {
            return [Color(hex: "#C2410C"), Color(hex: "#BE123C")]
        } else if title.contains("BUFFER") {
            return [Color(hex: "#0369A1"), Color(hex: "#1D4ED8")]
        } else {
            return gradientColors
        }
    }
    
    var body: some View {
        let isDark = colorScheme == .dark
        VStack(spacing: scaleMetrics.scaled(6, min: 4)) {
            // Header Pill
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: scaleMetrics.fontSize(9, min: 7.5), weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(
                        LinearGradient(
                            colors: isDark ? gradientColors : highContrastGradientColors,
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                Spacer(minLength: 2)
                headerAccessory
            }
            .padding(.horizontal, 4)
            
            // Gauge Content — capped dynamically so dials shrink smoothly instead of jumping up when wrapping
            content
                .frame(maxWidth: scaleMetrics.dialMaxDiameter)
                .frame(maxWidth: .infinity)
            
            // Micro Telemetry Footer
            VStack(spacing: 3) {
                Divider()
                    .overlay(MoraxTheme.border.opacity(0.6))
                
                HStack(spacing: 3) {
                    Text(footerLeft)
                        .font(.system(size: scaleMetrics.fontSize(8.5, min: 7), weight: .medium, design: .monospaced))
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                    
                    Spacer(minLength: 2)
                    
                    Text(footerRight)
                        .font(.system(size: scaleMetrics.fontSize(8.5, min: 7), weight: .bold, design: .monospaced))
                        .foregroundStyle(MoraxTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                .padding(.horizontal, 2)
                .padding(.top, 1)
            }
        }
        .padding(scaleMetrics.scaled(8, min: 5))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(isDark ? MoraxTheme.surfaceSubtle.opacity(0.4) : MoraxTheme.surface.opacity(0.85))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(MoraxTheme.border, lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: 10))
    }
}

private extension DialPodCard where HeaderAccessory == EmptyView {
    init(
        title: String,
        gradientColors: [Color],
        footerLeft: String,
        footerRight: String,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            gradientColors: gradientColors,
            footerLeft: footerLeft,
            footerRight: footerRight,
            headerAccessory: { EmptyView() },
            content: content
        )
    }
}



// MARK: - Application, Browser & System Cache Gauges Card
private struct AppAndSystemCacheCard: View {
    @State private var cacheTelemetry = CacheTelemetryService.shared
    let onInspectDomain: (AppCacheDomainMetrics) -> Void
    @State private var isHovered = false
    @Environment(\.dashboardScale) private var scaleMetrics
    
    private var snapshot: CacheSnapshot {
        cacheTelemetry.snapshot
    }
    
    private var isScanning: Bool {
        cacheTelemetry.isScanning
    }
    
    private var lastScannedDate: Date? {
        cacheTelemetry.lastScannedDate
    }
    
    private func triggerRefresh() {
        Task {
            await cacheTelemetry.refreshCacheTelemetry(force: true)
        }
    }
    
    private var isHeavyCache: Bool {
        snapshot.grandTotal > 50 * 1024 * 1024 * 1024 // > 50 GB
    }
    
    private var formattedLastScanString: String? {
        guard let date = lastScannedDate else { return nil }
        let calendar = Calendar.current
        let timeFormatter = DateFormatter()
        timeFormatter.timeStyle = .short
        timeFormatter.dateStyle = .none
        
        if calendar.isDateInToday(date) {
            return String(localized: "Aujourd'hui à \(timeFormatter.string(from: date))")
        } else if calendar.isDateInYesterday(date) {
            return String(localized: "Hier à \(timeFormatter.string(from: date))")
        } else {
            let dateFormatter = DateFormatter()
            dateFormatter.dateStyle = .short
            dateFormatter.timeStyle = .short
            return dateFormatter.string(from: date)
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: scaleMetrics.scaled(12, min: 8)) {
            // Header
            HStack(alignment: .center, spacing: 6) {
                HStack(spacing: scaleMetrics.scaled(8, min: 5)) {
                    ZStack {
                        Circle()
                            .fill(MoraxTheme.electricBlue.opacity(0.20))
                            .frame(width: scaleMetrics.scaled(22, min: 18), height: scaleMetrics.scaled(22, min: 18))
                        Image(systemName: "cylinder.split.1x2.fill")
                            .font(.system(size: scaleMetrics.fontSize(11, min: 9), weight: .bold))
                            .foregroundStyle(MoraxTheme.electricBlue)
                    }
                    
                    Text("EMPREINTE DES CACHES APPS & SYSTÈME")
                        .font(.system(size: scaleMetrics.fontSize(11, min: 9.5), weight: .bold, design: .rounded))
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    
                    if isScanning {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    
                    if !scaleMetrics.isCompact, let lastScan = formattedLastScanString {
                        Text("•")
                            .font(.system(size: 9))
                            .foregroundStyle(MoraxTheme.textMuted)
                        
                        HStack(spacing: 3) {
                            Image(systemName: "clock")
                                .font(.system(size: 8.5))
                            Text(lastScan)
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .foregroundStyle(MoraxTheme.electricBlue)
                        .lineLimit(1)
                    }
                }
                
                Spacer(minLength: 6)
                
                HStack(spacing: scaleMetrics.scaled(10, min: 6)) {
                    HStack(spacing: 5) {
                        Text(snapshot.formattedGrandTotal)
                            .font(.system(size: scaleMetrics.fontSize(13, min: 11), weight: .bold, design: .rounded))
                            .tabularFigures()
                            .foregroundStyle(isHeavyCache ? MoraxTheme.warningAmber : MoraxTheme.textPrimary)
                        if !scaleMetrics.isVeryCompact {
                            Text("Caches disque")
                                .font(.system(size: scaleMetrics.fontSize(9.5, min: 8.5), weight: .medium))
                                .foregroundStyle(MoraxTheme.textMuted)
                                .lineLimit(1)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    
                    Button(action: triggerRefresh) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: scaleMetrics.fontSize(10, min: 9), weight: .bold))
                            .foregroundStyle(MoraxTheme.textPrimary)
                            .rotationEffect(.degrees(isScanning ? 360 : 0))
                            .animation(isScanning ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: isScanning)
                            .padding(5)
                            .background(MoraxTheme.surfaceSubtle.opacity(0.6))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isScanning)
                    .help("Relancer l'analyse du cache maintenant")
                    .accessibilityLabel("Refresh cache telemetry")
                }
            }
            
            // Multi-segment proportional gauge bar
            MultiSegmentCacheBar(snapshot: snapshot, isScanning: isScanning)
            
            // Top Aggregation Metrics Row (Adaptive Clean Glass Pills)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: scaleMetrics.cacheAggregateMinWidth), spacing: 8)], spacing: 8) {
                CacheAggregatePill(
                    title: "Apps Pro",
                    subtitle: "Resolve, LR, PS, C1",
                    value: isScanning && snapshot.controlledAppsTotal == 0 ? String(localized: "Scan...") : snapshot.formattedControlledAppsTotal,
                    gradientColors: [MoraxTheme.cleanCrimson, MoraxTheme.vividRose],
                    icon: "camera.badge.ellipsis"
                )
                
                CacheAggregatePill(
                    title: "Navigateurs",
                    subtitle: "Safari, Chrome, Arc",
                    value: isScanning && snapshot.browsersSizeBytes == 0 ? String(localized: "Scan...") : snapshot.formattedBrowsersTotal,
                    gradientColors: [MoraxTheme.electricCyan, MoraxTheme.electricBlue],
                    icon: "globe"
                )
                
                CacheAggregatePill(
                    title: "Système macOS",
                    subtitle: "Caches & Logs",
                    value: isScanning && snapshot.systemSizeBytes == 0 ? String(localized: "Scan...") : snapshot.formattedSystemTotal,
                    gradientColors: [MoraxTheme.vividPurple, MoraxTheme.deepIndigo],
                    icon: "internaldrive"
                )
            }
            
            Divider()
                .overlay(MoraxTheme.border.opacity(0.6))
            
            // Per-Domain Interactive Gauges Grid (Adaptive columns based on width)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: scaleMetrics.cacheDomainMinWidth), spacing: 8)], spacing: 8) {
                ForEach(snapshot.domains) { domain in
                    AppDomainGaugeCard(
                        domain: domain,
                        grandTotal: max(1, snapshot.grandTotal),
                        onInspect: {
                            onInspectDomain(domain)
                        }
                    )
                }
            }
        }
        .padding(scaleMetrics.cardPadding)
        .cleanGlassCard(cornerRadius: 16, isHovered: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Multi-Segment Cache Bar
private struct MultiSegmentCacheBar: View {
    let snapshot: CacheSnapshot
    var isScanning: Bool = false
    
    private var totalBytes: Int64 {
        max(1, snapshot.grandTotal)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                
                if snapshot.grandTotal == 0 {
                    HStack(spacing: 6) {
                        if isScanning {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Calcul des fichiers de cache sur disque...")
                                .font(.system(size: 9.5))
                                .foregroundStyle(MoraxTheme.textMuted)
                        } else {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(MoraxTheme.surfaceSubtle.opacity(0.5))
                        }
                    }
                    .frame(width: width, height: 9, alignment: .leading)
                } else {
                    HStack(spacing: 2) {
                        ForEach(snapshot.domains.filter { $0.sizeBytes > 0 }) { domain in
                            let fraction = CGFloat(domain.sizeBytes) / CGFloat(totalBytes)
                            let segmentWidth = max(4, fraction * (width - CGFloat(snapshot.domains.count * 2)))
                            
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(hex: domain.accentColorHex))
                                .frame(width: segmentWidth, height: 9)
                                .shadow(color: Color(hex: domain.accentColorHex).opacity(0.4), radius: 2)
                                .help("\(domain.name): \(domain.formattedSize) (\(String(format: "%.1f%%", fraction * 100)))")
                        }
                    }
                    .clipShape(.rect(cornerRadius: 4))
                }
            }
            .frame(height: 9)
            .accessibilityLabel("Proportional cache usage gauge")
            .accessibilityValue(snapshot.formattedGrandTotal)
            
            // Legend
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(snapshot.domains) { domain in
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color(hex: domain.accentColorHex))
                                .frame(width: 6, height: 6)
                                .shadow(color: Color(hex: domain.accentColorHex).opacity(0.6), radius: 2)
                            
                            Text(domain.shortName)
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(MoraxTheme.textSecondary)
                            
                            Text(domain.formattedSize)
                                .font(.system(size: 9.5, design: .monospaced))
                                .tabularFigures()
                                .foregroundStyle(MoraxTheme.textMuted)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Cache Aggregate Pill
private struct CacheAggregatePill: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let value: String
    let gradientColors: [Color]
    let icon: String
    @Environment(\.dashboardScale) private var scaleMetrics
    
    var body: some View {
        HStack(spacing: scaleMetrics.scaled(8, min: 5)) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(
                        LinearGradient(
                            colors: gradientColors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: scaleMetrics.scaled(24, min: 20), height: scaleMetrics.scaled(24, min: 20))
                    .shadow(color: gradientColors.first?.opacity(0.3) ?? .clear, radius: 3)
                
                Image(systemName: icon)
                    .font(.system(size: scaleMetrics.fontSize(11, min: 9), weight: .bold))
                    .foregroundStyle(Color.white)
            }
            
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: scaleMetrics.fontSize(10, min: 9), weight: .bold, design: .rounded))
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                
                Text(subtitle)
                    .font(.system(size: scaleMetrics.fontSize(8, min: 7)))
                    .foregroundStyle(MoraxTheme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            
            Spacer(minLength: 4)
            
            Text(value)
                .font(.system(size: scaleMetrics.fontSize(11, min: 9.5), weight: .bold, design: .rounded))
                .tabularFigures()
                .foregroundStyle(MoraxTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, scaleMetrics.scaled(10, min: 7))
        .padding(.vertical, scaleMetrics.scaled(7, min: 5))
        .background(MoraxTheme.surfaceSubtle.opacity(0.5))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(MoraxTheme.border.opacity(0.6), lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: 8))
    }
}

// MARK: - App Domain Gauge Card
private struct AppDomainGaugeCard: View {
    let domain: AppCacheDomainMetrics
    let grandTotal: Int64
    let onInspect: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dashboardScale) private var scaleMetrics
    
    private var fraction: Double {
        guard grandTotal > 0 else { return 0 }
        return min(1.0, Double(domain.sizeBytes) / Double(grandTotal))
    }
    
    private var domainAccentColor: Color {
        guard colorScheme == .light else { return Color(hex: domain.accentColorHex) }
        let h = domain.accentColorHex.uppercased()
        if h == "#31A8FF" || h == "#00E5FF" || h == "#38BDF8" {
            return Color(hex: "#0369A1")
        } else if h == "#F59E0B" || h == "#FB923C" {
            return Color(hex: "#B45309")
        } else if h == "#A855F7" || h == "#8B5CF6" {
            return Color(hex: "#7E22CE")
        } else if h == "#FF2E93" || h == "#EC4899" {
            return Color(hex: "#BE123C")
        } else {
            return Color(hex: domain.accentColorHex)
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(domainAccentColor.opacity(0.18))
                        .frame(width: scaleMetrics.scaled(18, min: 15), height: scaleMetrics.scaled(18, min: 15))
                    Image(systemName: domain.iconName)
                        .font(.system(size: scaleMetrics.fontSize(8.5, min: 7.5), weight: .bold))
                        .foregroundStyle(domainAccentColor)
                }
                
                Text(scaleMetrics.isCompact ? domain.shortName : domain.name)
                    .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .bold, design: .rounded))
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                
                Spacer(minLength: 2)
                
                Text(domain.formattedSize)
                    .font(.system(size: scaleMetrics.fontSize(10, min: 8.5), weight: .bold, design: .rounded))
                    .tabularFigures()
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                
                Button(action: onInspect) {
                    Image(systemName: "chevron.right.circle.fill")
                        .font(.system(size: scaleMetrics.fontSize(10, min: 8.5)))
                        .foregroundStyle(MoraxTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Détails du cache \(domain.name)")
            }
            
            // Progress Bar + Stats
            HStack(spacing: 5) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(MoraxTheme.border.opacity(0.5))
                            .frame(height: 3.5)
                        
                        Capsule()
                            .fill(domainAccentColor)
                            .frame(width: max(3, geo.size.width * CGFloat(fraction)), height: 3.5)
                            .shadow(color: domainAccentColor.opacity(0.4), radius: 2)
                    }
                }
                .frame(height: 3.5)
                
                HStack(spacing: 3) {
                    Text(String(format: "%.1f%%", fraction * 100))
                        .font(.system(size: scaleMetrics.fontSize(8.5, min: 7.5), weight: .bold, design: .monospaced))
                        .foregroundStyle(MoraxTheme.textSecondary)
                    
                    Text("•")
                        .font(.system(size: 6))
                        .foregroundStyle(MoraxTheme.textMuted)
                    
                    Text("\(domain.items.count) réc")
                        .font(.system(size: scaleMetrics.fontSize(8, min: 7), design: .monospaced))
                        .foregroundStyle(MoraxTheme.textMuted)
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, scaleMetrics.scaled(9, min: 7))
        .padding(.vertical, scaleMetrics.scaled(7, min: 5))
        .background(MoraxTheme.surfaceSubtle.opacity(isHovered ? 0.7 : 0.45))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isHovered ? domainAccentColor.opacity(0.4) : MoraxTheme.border.opacity(0.6), lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: 8))
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Cache Breakdown Detail Sheet
private struct CacheBreakdownDetailSheet: View {
    let domain: AppCacheDomainMetrics
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color(hex: domain.accentColorHex).opacity(0.2))
                            .frame(width: 40, height: 40)
                        Image(systemName: domain.iconName)
                            .font(.title2)
                            .foregroundStyle(Color(hex: domain.accentColorHex))
                    }
                    
                    VStack(alignment: .leading, spacing: 2) {
                        Text(domain.name)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(MoraxTheme.textPrimary)
                        Text("Détail des répertoires et caches identifiés")
                            .font(.caption)
                            .foregroundStyle(MoraxTheme.textSecondary)
                    }
                }
                
                Spacer()
                
                Text(domain.formattedSize)
                    .font(.title2.weight(.bold))
                    .tabularFigures()
                    .foregroundStyle(MoraxTheme.textPrimary)
                
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(MoraxTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            
            Divider()
                .overlay(MoraxTheme.border.opacity(0.6))
            
            // List of items
            if domain.items.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(MoraxTheme.successGreen)
                    Text("Aucun fichier de cache encombrant détecté pour \(domain.name)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MoraxTheme.textSecondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List(domain.items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MoraxTheme.textPrimary)
                            
                            Spacer()
                            
                            Text(item.formattedSize)
                                .font(.caption.weight(.bold))
                                .tabularFigures()
                                .foregroundStyle(MoraxTheme.textPrimary)
                        }
                        
                        Text(item.path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(MoraxTheme.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            
            // Footer
            HStack {
                Text("\(domain.items.count) élément(s) détecté(s). Nettoyable via l'onglet Espace & Nettoyage.")
                    .font(.caption)
                    .foregroundStyle(MoraxTheme.textSecondary)
                
                Spacer()
                
                Button(action: { dismiss() }) {
                    Text("Fermer")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(
                            LinearGradient(
                                colors: [Color(hex: "#00E5FF"), Color(hex: "#FF2E93")],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(.capsule)
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .background(MoraxTheme.surfaceSubtle.opacity(0.6))
        }
        .frame(minWidth: 540, minHeight: 400)
        .background(CleanMyMacBackground())
    }
}

#Preview("Cockpit Dashboard") {
    DashboardView()
        .frame(width: 1080, height: 850)
}
