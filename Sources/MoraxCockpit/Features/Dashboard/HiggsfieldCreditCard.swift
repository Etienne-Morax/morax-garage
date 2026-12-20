import SwiftUI
import AppKit
import MoraxCockpitKit

/// Carte CleanMyMac / Liquid Glass affichant la jauge et les crédits du compte Higgsfield.ai,
/// avec connexion en 1-clic et configuration directe du numéro / ID de workspace.
public struct HiggsfieldCreditCard: View {
    @State private var service = HiggsfieldCreditService.shared
    private var settings = AppSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dashboardScale) private var scaleMetrics
    
    @State private var workspaceInput: String = ""
    @State private var isApplyingWorkspace = false
    @State private var showWorkspaceInput = false
    @State private var actionFeedbackMessage: String? = nil
    @State private var availableWorkspaces: [String] = []
    @State private var isLoadingWorkspaces = false
    
    public init() {}
    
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
    
    public var body: some View {
        let state = service.state
        let snapshot = service.cachedSnapshot
        let renewal = HiggsfieldRenewal(storedDay: settings.higgsfieldRenewalDay, now: service.currentDate)
        let iconSize = isCompactLayout ? scaleMetrics.scaled(22, min: 18) : scaleMetrics.scaled(28, min: 22)
        
        VStack(alignment: .leading, spacing: isCompactLayout ? scaleMetrics.scaled(8, min: 6) : scaleMetrics.scaled(12, min: 8)) {
            // Header Row
            HStack(alignment: .center, spacing: isCompactLayout ? 5 : scaleMetrics.scaled(10, min: 6)) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: isDarkMode
                                ? [Color(hex: "#8B5CF6").opacity(0.25), Color(hex: "#EC4899").opacity(0.20)]
                                : [MoraxTheme.cleanPurple.opacity(0.18), MoraxTheme.hotPink.opacity(0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: iconSize, height: iconSize)
                    
                    Image(systemName: "sparkles")
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(10.5, min: 8.5) : scaleMetrics.fontSize(13, min: 10), weight: .bold))
                        .foregroundStyle(MoraxTheme.cleanPurple)
                }
                
                HStack(spacing: 5) {
                    Text("HIGGSFIELD AI")
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(11, min: 9) : scaleMetrics.fontSize(12.5, min: 10), weight: .black, design: .rounded))
                        .foregroundStyle(MoraxTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if !isCompactLayout {
                        ViewThatFits(in: .horizontal) {
                            creditsTag
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                }
                
                Spacer(minLength: 4)
                
                // Status Badge / Connection Button
                if case .unauthenticated = state {
                    Button(action: {
                        launchOneClickLogin()
                    }) {
                        HStack(spacing: isCompactLayout ? 3 : 4) {
                            Image(systemName: "person.badge.key.fill")
                                .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(7.5, min: 6.8) : scaleMetrics.fontSize(8.5, min: 7.5)))
                            Text("Connexion")
                                .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(7.5, min: 6.8) : scaleMetrics.fontSize(8.5, min: 7.5), weight: .bold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, isCompactLayout ? 5 : scaleMetrics.scaled(7, min: 5.5))
                        .padding(.vertical, isCompactLayout ? 2.5 : 3.5)
                        .background(
                            LinearGradient(
                                colors: [Color(hex: "#8B5CF6"), Color(hex: "#A855F7")],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .foregroundStyle(Color.white)
                        .clipShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(2)
                    .help("Lancer la connexion OAuth dans le navigateur via le CLI")
                } else {
                    statusBadge(for: state)
                        .layoutPriority(2)
                }
                
                // Manual Refresh Button
                Button(action: {
                    Task {
                        await service.refresh()
                    }
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(9, min: 8) : scaleMetrics.fontSize(10.5, min: 9), weight: .bold))
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .rotationEffect(.degrees(service.isRefreshing ? 360 : 0))
                        .animation(service.isRefreshing ? .linear(duration: 0.6).repeatForever(autoreverses: false) : .default, value: service.isRefreshing)
                        .padding(isCompactLayout ? 3.5 : (scaleMetrics.isCompact ? 4 : 5))
                        .background(MoraxTheme.surfaceSubtle)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(MoraxTheme.border.opacity(0.8), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .disabled(service.isRefreshing)
                .help("Actualiser le solde Higgsfield")
            }
            
            // Content Body
            if isCompactLayout {
                VStack(alignment: .center, spacing: scaleMetrics.scaled(8, min: 6)) {
                    creditDialPod(snapshot: snapshot, state: state)
                    metadataColumn(snapshot: snapshot, renewal: renewal)
                }
            } else {
                HStack(alignment: .center, spacing: scaleMetrics.scaled(10, min: 7)) {
                    creditDialPod(snapshot: snapshot, state: state)
                        .frame(width: scaleMetrics.creditDialPodWidth)
                    metadataColumn(snapshot: snapshot, renewal: renewal)
                }
            }
            
            // Contextual workspace configuration when required
            if case .workspaceRequired = state {
                workspaceControlSection(for: state)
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
        .accessibilityLabel(accessibilityLabel(for: state, snapshot: snapshot, renewal: renewal))
    }

    @ViewBuilder
    private func metadataColumn(snapshot: HiggsfieldCreditSnapshot?, renewal: HiggsfieldRenewal?) -> some View {
        VStack(alignment: .leading, spacing: isCompactLayout ? scaleMetrics.scaled(5, min: 4) : scaleMetrics.scaled(8, min: 5)) {
            metadataRow(
                icon: "creditcard",
                value: (snapshot?.formattedCredits).map { String(localized: "\($0) crédits") } ?? "—",
                accent: snapshot?.formattedCredits == nil
                    ? MoraxTheme.textMuted
                    : (snapshot?.isStale == true ? MoraxTheme.warningAmber : MoraxTheme.textPrimary)
            )
            .help("Solde restant")

            if let renewal {
                metadataRow(
                    icon: "calendar",
                    value: renewal.dateLabel,
                    detail: renewal.countdownLabel,
                    accent: renewalAccent(for: renewal.urgency),
                    detailAccent: renewal.urgency == .distant ? MoraxTheme.textMuted : MoraxTheme.warningAmber
                )
                .help("Renouvellement de l'abonnement, à régler dans Réglages › Higgsfield.ai")

                metadataRow(
                    icon: "arrow.clockwise",
                    value: renewal.monthlyResetDateLabel,
                    detail: renewal.monthlyResetCountdownLabel,
                    accent: MoraxTheme.textPrimary
                )
                .help("Recharge mensuelle des crédits, le même jour du mois que le renouvellement")
            }

            if let feedback = actionFeedbackMessage {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(MoraxTheme.successGreen)
                    Text(feedback)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(MoraxTheme.successGreen)
                }
                .padding(.vertical, 1)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func renewalAccent(for urgency: HiggsfieldRenewal.Urgency) -> Color {
        switch urgency {
        case .distant: return MoraxTheme.textPrimary
        case .soon, .past: return MoraxTheme.warningAmber
        }
    }
    
    private var creditsTag: some View {
        Text("CRÉDITS")
            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                isDarkMode
                ? Color(hex: "#A855F7").opacity(0.18)
                : MoraxTheme.cleanPurple.opacity(0.14)
            )
            .foregroundStyle(MoraxTheme.cleanPurple)
            .clipShape(.rect(cornerRadius: 3.5))
    }

    // MARK: - Credit Dial Pod
    @ViewBuilder
    private func creditDialPod(snapshot: HiggsfieldCreditSnapshot?, state: HiggsfieldCreditState) -> some View {
        let hasValue = snapshot?.credits != nil
        let creditsString = snapshot?.formattedCredits ?? "—"
        let isStale = snapshot?.isStale ?? false
        let strokeWidth = max(3.6, (isCompactLayout ? 4.4 : 5.0) * scaleMetrics.scale)
        
        VStack(spacing: 4) {
            ZStack {
                // Background Track Arc
                CleanArcRingShape(startAngle: 140, sweepAngle: 260)
                    .stroke(
                        isDarkMode ? Color.white.opacity(0.08) : Color.black.opacity(0.10),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )
                
                // Active Glowing Arc if data is live/stale
                if hasValue {
                    CleanArcRingShape(startAngle: 140, sweepAngle: 260 * 0.75)
                        .stroke(
                            LinearGradient(
                                colors: isStale
                                    ? (isDarkMode ? [MoraxTheme.warningAmber, Color(hex: "#FB923C")] : [Color(hex: "#B45309"), Color(hex: "#EA580C")])
                                    : (isDarkMode ? [Color(hex: "#A855F7"), Color(hex: "#EC4899")] : [Color(hex: "#7E22CE"), Color(hex: "#BE185D")]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                        )
                }
                
                // Central Digital Readout
                VStack(spacing: 1) {
                    Text(creditsString)
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(15.5, min: 12) : scaleMetrics.fontSize(18, min: 13), weight: .black, design: .rounded))
                        .foregroundStyle(hasValue ? MoraxTheme.textPrimary : MoraxTheme.textMuted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: activeRingWidth * 0.74)
                    
                    Text("CRÉDITS")
                        .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(7, min: 6) : scaleMetrics.fontSize(7.5, min: 6.5), weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(hasValue ? (isStale ? MoraxTheme.warningAmber : (isDarkMode ? Color(hex: "#C084FC") : Color(hex: "#7E22CE"))) : MoraxTheme.textMuted)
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
    
    // MARK: - Metadata Row Component
    private func metadataRow(
        icon: String,
        value: String,
        detail: String? = nil,
        accent: Color,
        detailAccent: Color = MoraxTheme.textMuted
    ) -> some View {
        HStack(spacing: scaleMetrics.scaled(7, min: 4)) {
            Image(systemName: icon)
                .font(.system(size: scaleMetrics.fontSize(10.5, min: 8.5)))
                .foregroundStyle(MoraxTheme.textMuted)
                .frame(width: scaleMetrics.scaled(15, min: 12))

            Text(value)
                .font(.system(size: scaleMetrics.fontSize(11, min: 9), weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .layoutPriority(1)

            if let detail {
                Spacer(minLength: 4)
                Text(detail)
                    .font(.system(size: scaleMetrics.fontSize(10, min: 8), weight: .medium))
                    .foregroundStyle(detailAccent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
    
    // MARK: - Workspace Control & Input Section
    @ViewBuilder
    private func workspaceControlSection(for state: HiggsfieldCreditState) -> some View {
        let isWorkspaceNeeded: Bool = {
            if case .workspaceRequired = state { return true }
            return false
        }()
        
        VStack(alignment: .leading, spacing: 6) {
            // Workspace Header / Toggle
            HStack(spacing: 5) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color(hex: "#A855F7"))
                
                Text("WORKSPACE / NUMÉRO DE COMPTE")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(MoraxTheme.textSecondary)
                
                Spacer()
                
                if !isWorkspaceNeeded {
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showWorkspaceInput.toggle()
                        }
                    }) {
                        Text(showWorkspaceInput ? String(localized: "Masquer") : String(localized: "Changer"))
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color(hex: "#C084FC"))
                    }
                    .buttonStyle(.plain)
                }
            }
            
            // Input Bar (always visible if workspaceRequired, or toggleable)
            if isWorkspaceNeeded || showWorkspaceInput {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        TextField("Numéro ou ID (ex: 12345)", text: $workspaceInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 10, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(MoraxTheme.surfaceSubtle)
                            .clipShape(.rect(cornerRadius: 5))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(MoraxTheme.border, lineWidth: 0.75)
                            )
                            .onSubmit {
                                applyWorkspaceID()
                            }
                        
                        // Apply Button
                        Button(action: {
                            applyWorkspaceID()
                        }) {
                            if isApplyingWorkspace {
                                ProgressView()
                                    .controlSize(.mini)
                                    .frame(width: 48, height: 20)
                            } else {
                                Text("Valider")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4.5)
                                    .background(Color(hex: "#A855F7"))
                                    .foregroundStyle(Color.white)
                                    .clipShape(.rect(cornerRadius: 5))
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(workspaceInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isApplyingWorkspace)
                        
                        // Reset / Unset Workspace Button
                        Button(action: {
                            unsetWorkspaceID()
                        }) {
                            Text("Par défaut")
                                .font(.system(size: 8.5, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4.5)
                                .background(MoraxTheme.surfaceSubtle)
                                .foregroundStyle(MoraxTheme.textSecondary)
                                .clipShape(.rect(cornerRadius: 5))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(MoraxTheme.border.opacity(0.8), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Réinitialiser le workspace vers le compte personnel par défaut")
                    }
                    
                    // Helper List of Workspaces (if available)
                    if !availableWorkspaces.isEmpty {
                        HStack(spacing: 4) {
                            Text("Disponibles :")
                                .font(.system(size: 8.5))
                                .foregroundStyle(MoraxTheme.textMuted)
                            ForEach(availableWorkspaces.prefix(3), id: \.self) { ws in
                                Button(action: {
                                    workspaceInput = ws
                                    applyWorkspaceID()
                                }) {
                                    Text(ws)
                                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1.5)
                                        .background(Color(hex: "#A855F7").opacity(0.15))
                                        .foregroundStyle(Color(hex: "#C084FC"))
                                        .clipShape(.rect(cornerRadius: 3))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 1)
                    }
                }
                .padding(6)
                .background(Color(hex: "#A855F7").opacity(0.06))
                .clipShape(.rect(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color(hex: "#A855F7").opacity(0.2), lineWidth: 0.75)
                )
            }
        }
        .padding(.top, 2)
    }
    
    // MARK: - Status Badge
    private func statusBadge(for state: HiggsfieldCreditState) -> some View {
        let (label, color): (String, Color) = {
            switch state {
            case .live:
                return (String(localized: "Live"), MoraxTheme.successGreen)
            case .stale:
                return (String(localized: "Périmé"), MoraxTheme.warningAmber)
            case .loading:
                return (String(localized: "Chargement"), MoraxTheme.infoBlue)
            case .unauthenticated:
                return (String(localized: "Non connecté"), MoraxTheme.warningAmber)
            case .workspaceRequired:
                return (String(localized: "Workspace Requis"), MoraxTheme.warningAmber)
            case .cliUnavailable:
                return (String(localized: "CLI Indisponible"), MoraxTheme.textMuted)
            case .timeout:
                return (String(localized: "Timeout"), MoraxTheme.warningAmber)
            case .malformedResponse:
                return (String(localized: "Réponse invalide"), MoraxTheme.neonRose)
            case .disabled:
                return (String(localized: "Désactivé"), MoraxTheme.textMuted)
            case .error:
                return (String(localized: "Erreur"), MoraxTheme.neonRose)
            }
        }()
        
        return HStack(spacing: isCompactLayout ? 3 : 4) {
            Circle()
                .fill(color)
                .frame(width: isCompactLayout ? 4.5 : 5.5, height: isCompactLayout ? 4.5 : 5.5)
            
            Text(label.uppercased())
                .font(.system(size: isCompactLayout ? scaleMetrics.fontSize(7.5, min: 6.8) : scaleMetrics.fontSize(8.5, min: 7.5), weight: .bold, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, isCompactLayout ? 5 : scaleMetrics.scaled(7, min: 5.5))
        .padding(.vertical, isCompactLayout ? 2.5 : 3)
        .background(color.opacity(0.12))
        .clipShape(.capsule)
        .overlay(
            Capsule()
                .stroke(color.opacity(0.3), lineWidth: 0.75)
        )
    }
    
    // MARK: - Actions
    
    /// Lance la connexion OAuth 1-clic dans le navigateur via le Terminal
    private func launchOneClickLogin() {
        let opened = HiggsfieldCLI.binaryNames.lazy
            .compactMap { ToolRegistry.shared.resolveBinaryPath(name: $0) }
            .first
            .map { TerminalLauncher.run(scriptName: "higgsfield-login", executable: $0, arguments: HiggsfieldCLI.loginArguments) } ?? false
        guard opened else {
            TerminalLauncher.copy(HiggsfieldCLI.loginCommand)
            showFeedback(String(localized: "Commande copiée : collez-la dans le Terminal"))
            return
        }
        showFeedback(String(localized: "Connexion lancée dans le Terminal"))

        // Re-read the account once the browser sign-in had time to finish.
        Task {
            try? await Task.sleep(for: .seconds(10))
            await service.refresh()
            try? await Task.sleep(for: .seconds(20))
            await service.refresh()
        }
    }

    private func applyWorkspaceID() {
        let trimmed = workspaceInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        
        isApplyingWorkspace = true
        Task {
            let success = await service.setWorkspace(id: trimmed)
            isApplyingWorkspace = false
            if success {
                showFeedback(String(localized: "Workspace \(trimmed) appliqué !"))
                showWorkspaceInput = false
            } else {
                showFeedback(String(localized: "Erreur lors de la configuration du workspace"))
            }
        }
    }
    
    private func unsetWorkspaceID() {
        isApplyingWorkspace = true
        Task {
            let success = await service.unsetWorkspace()
            isApplyingWorkspace = false
            workspaceInput = ""
            if success {
                showFeedback(String(localized: "Workspace réinitialisé !"))
            }
        }
    }
    
    private func showFeedback(_ text: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            actionFeedbackMessage = text
        }
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            withAnimation(.easeInOut(duration: 0.2)) {
                if actionFeedbackMessage == text {
                    actionFeedbackMessage = nil
                }
            }
        }
    }
    
    // MARK: - Accessibility
    private func accessibilityLabel(
        for state: HiggsfieldCreditState,
        snapshot: HiggsfieldCreditSnapshot?,
        renewal: HiggsfieldRenewal?
    ) -> String {
        let renewalSuffix = renewal.map { ", \($0.accessibilityLabel)" } ?? ""
        if let snapshot = snapshot, snapshot.credits != nil {
            let planSuffix = snapshot.plan.map { String(localized: ", Plan \($0)") } ?? ""
            let staleSuffix = snapshot.isStale ? String(localized: ", relevé périmé") : ""
            return String(localized: "Higgsfield AI : \(snapshot.formattedCredits) crédits restants\(planSuffix)\(staleSuffix)\(renewalSuffix)")
        }
        switch state {
        case .unauthenticated:
            return String(localized: "Higgsfield AI : non authentifié, bouton Me connecter au compte disponible")
        case .workspaceRequired:
            return String(localized: "Higgsfield AI : numéro ou identifiant de workspace requis, champ de saisie disponible")
        case .cliUnavailable:
            return String(localized: "Higgsfield AI : CLI non détecté")
        case .loading:
            return String(localized: "Higgsfield AI : chargement du solde de crédits")
        case .timeout:
            return String(localized: "Higgsfield AI : délai de connexion dépassé")
        default:
            return String(localized: "Higgsfield AI : solde de crédits indisponible")
        }
    }
}

// MARK: - CleanArcRingShape
struct CleanArcRingShape: Shape {
    let startAngle: Double
    let sweepAngle: Double
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = max(2, min(rect.width, rect.height) / 2.0 - 4)
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(startAngle),
            endAngle: .degrees(startAngle + sweepAngle),
            clockwise: false
        )
        return path
    }
}
