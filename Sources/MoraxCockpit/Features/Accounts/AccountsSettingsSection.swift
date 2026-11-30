import SwiftUI
import MoraxCockpitKit

/// Settings > Comptes: one row per external account, with its state and the one
/// action that moves it forward (install, sign in, sign out).
struct AccountsSettingsSection: View {
    @State private var claudeSubscription = ClaudeSubscriptionAccountProvider()
    @State private var higgsfield = HiggsfieldAccountProvider()
    @State private var metaMuse = MetaMuseAccountProvider()
    @State private var openAI = AdminKeyAccountProvider.openAI()
    @State private var anthropic = AdminKeyAccountProvider.anthropic()
    @State private var usageCockpit = UsageCockpitAccountProvider()
    @State private var feedback: String?
    @State private var isConfirmingHiggsfieldLogout = false
    @State private var isConfirmingOpenAIRemoval = false
    @State private var isConfirmingClaudeBridge = false
    @State private var isConfirmingAnthropicRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Comptes").font(.headline).foregroundStyle(MoraxTheme.textPrimary)
                Spacer()
                Button("Vérifier") { Task { await refreshAll() } }
            }
            Text("Tous facultatifs. L'app ne garde aucun jeton de session : les CLI restent connectés de leur côté, les clés collées vont au trousseau.")
                .font(.caption).foregroundStyle(MoraxTheme.textSecondary)

            AccountRow(name: claudeSubscription.displayName, purpose: claudeSubscription.purpose, state: claudeSubscription.state) {
                if claudeSubscription.isEnabled {
                    Button("Désactiver") { toggleClaudeBridge(enable: false) }
                } else if case .notConnected = claudeSubscription.state {
                    Button("Activer…") { isConfirmingClaudeBridge = true }
                }
            }
            Divider().overlay(MoraxTheme.border.opacity(0.8))
            AccountRow(name: higgsfield.displayName, purpose: higgsfield.purpose, state: higgsfield.state) {
                higgsfieldAction
            }
            Divider().overlay(MoraxTheme.border.opacity(0.8))
            AccountRow(name: metaMuse.displayName, purpose: metaMuse.purpose, state: metaMuse.state) {
                metaMuseAction
            }
            Divider().overlay(MoraxTheme.border.opacity(0.8))
            AccountRow(name: openAI.displayName, purpose: openAI.purpose, state: openAI.state) {
                if openAI.state.isConnected {
                    Button("Retirer la clé") { isConfirmingOpenAIRemoval = true }
                }
            }
            Divider().overlay(MoraxTheme.border.opacity(0.8))
            AccountRow(name: anthropic.displayName, purpose: anthropic.purpose, state: anthropic.state) {
                if anthropic.state.isConnected {
                    Button("Retirer la clé") { isConfirmingAnthropicRemoval = true }
                }
            }
            Divider().overlay(MoraxTheme.border.opacity(0.8))
            AccountRow(name: usageCockpit.displayName, purpose: usageCockpit.purpose, state: usageCockpit.state) {
                EmptyView()
            }

            if let feedback {
                Text(feedback).font(.caption).foregroundStyle(MoraxTheme.textSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MoraxTheme.surface)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MoraxTheme.border, lineWidth: 1))
        .task { await refreshAll() }
        .alert("Activer la jauge d'abonnement Claude ?", isPresented: $isConfirmingClaudeBridge) {
            Button("Activer") { toggleClaudeBridge(enable: true) }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("""
            Morax Garage va modifier ~/.claude/settings.json pour que Claude Code lui transmette ses limites d'abonnement (5 h et 7 jours) via sa ligne d'état.
            • Seules ces limites sont enregistrées, en local. Aucune connexion Claude.ai, aucun jeton n'est lu.
            • Votre ligne d'état actuelle continue de s'afficher, et une copie de settings.json est gardée.
            • Le fichier est réécrit avec une mise en forme normalisée.
            • « Désactiver » remet la ligne d'état d'avant.
            """)
        }
        .confirmationDialog("Se déconnecter de Higgsfield ?", isPresented: $isConfirmingHiggsfieldLogout) {
            Button("Se déconnecter", role: .destructive) {
                Task {
                    let ok = await higgsfield.disconnect()
                    feedback = ok ? String(localized: "Higgsfield déconnecté (aussi dans le Terminal).") : String(localized: "La déconnexion Higgsfield a échoué.")
                }
            }
        } message: {
            Text("Lance `higgsfield auth logout` : le CLI est déconnecté pour tout le Mac, Terminal compris.")
        }
        .confirmationDialog("Retirer la clé Admin API Anthropic du trousseau ?", isPresented: $isConfirmingAnthropicRemoval) {
            Button("Retirer", role: .destructive) {
                Task {
                    let ok = await anthropic.disconnect()
                    feedback = ok ? String(localized: "Clé Anthropic retirée.") : String(localized: "Impossible de retirer la clé Anthropic.")
                }
            }
        }
        .confirmationDialog("Retirer la clé admin OpenAI du trousseau ?", isPresented: $isConfirmingOpenAIRemoval) {
            Button("Retirer", role: .destructive) {
                Task {
                    let ok = await openAI.disconnect()
                    feedback = ok ? String(localized: "Clé OpenAI retirée.") : String(localized: "Impossible de retirer la clé OpenAI.")
                }
            }
        }
    }

    @ViewBuilder
    private var higgsfieldAction: some View {
        switch higgsfield.state {
        case .notInstalled(let command):
            copyButton(command)
        case .notConnected:
            Button("Se connecter") { signIn(scriptName: "higgsfield-login", path: higgsfield.cliPath, arguments: HiggsfieldCLI.loginArguments, fallback: HiggsfieldCLI.loginCommand) {
                await higgsfield.refresh()
            } }
        case .connected:
            Button("Se déconnecter") { isConfirmingHiggsfieldLogout = true }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var metaMuseAction: some View {
        switch metaMuse.state {
        case .notConnected:
            Button("Se connecter") { signIn(scriptName: "muse-login", path: metaMuse.cliPath, arguments: ["login"], fallback: MetaMuseCLI.loginCommand) {
                await metaMuse.refresh()
            } }
        default:
            EmptyView()
        }
    }

    private func toggleClaudeBridge(enable: Bool) {
        Task {
            do {
                if enable {
                    try await claudeSubscription.enable()
                    feedback = String(localized: "Jauge activée. Elle se remplit après la prochaine réponse dans une session Claude Code.")
                } else {
                    try await claudeSubscription.disable()
                    feedback = String(localized: "Jauge désactivée, ligne d'état précédente remise.")
                }
            } catch {
                feedback = (error as? ClaudeStatusLineBridge.BridgeError)?.description ?? error.localizedDescription
            }
        }
    }

    private func copyButton(_ command: String) -> some View {
        Button("Copier la commande") {
            TerminalLauncher.copy(command)
            feedback = String(localized: "Copié : \(command)")
        }
    }

    /// Opens Terminal on the CLI's own sign-in; the CLI then opens the browser.
    private func signIn(scriptName: String, path: String?, arguments: [String], fallback: String, refresh: @escaping @MainActor () async -> Void) {
        guard let path, TerminalLauncher.run(scriptName: scriptName, executable: path, arguments: arguments) else {
            TerminalLauncher.copy(fallback)
            feedback = String(localized: "Commande copiée : collez-la dans le Terminal.")
            return
        }
        feedback = String(localized: "Connexion ouverte dans le Terminal. Revenez ici puis cliquez sur Vérifier.")
        Task {
            try? await Task.sleep(for: .seconds(15))
            await refresh()
        }
    }

    private func refreshAll() async {
        async let z: Void = claudeSubscription.refresh()
        async let a: Void = higgsfield.refresh()
        async let b: Void = metaMuse.refresh()
        async let c: Void = openAI.refresh()
        async let d: Void = usageCockpit.refresh()
        async let e: Void = anthropic.refresh()
        _ = await (z, a, b, c, d, e)
    }
}

private struct AccountRow<Action: View>: View {
    let name: String
    let purpose: String
    let state: AccountConnectionState
    @ViewBuilder let action: () -> Action

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(MoraxTheme.textPrimary)
                    statePill
                }
                Text(purpose).font(.caption).foregroundStyle(MoraxTheme.textSecondary)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(MoraxTheme.textMuted)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            action()
        }
        .accessibilityElement(children: .contain)
    }

    private var detail: String? {
        switch state {
        case .notInstalled(let command): return command
        case .notConnected(let hint): return hint
        case .connected(let detail): return detail
        case .error(let message): return message
        case .checking: return nil
        }
    }

    private var statePill: some View {
        Text(state.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(pillColor)
            .background(pillColor.opacity(0.14), in: Capsule())
            .accessibilityLabel("État : \(state.label)")
    }

    private var pillColor: Color {
        switch state {
        case .connected: return .green
        case .notConnected, .notInstalled: return .orange
        case .error: return .red
        case .checking: return .secondary
        }
    }
}
