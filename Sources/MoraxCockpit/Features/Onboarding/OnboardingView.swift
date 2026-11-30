import SwiftUI
import MoraxCockpitKit

/// First-launch walkthrough. Every step can be skipped; nothing is turned on
/// without the user choosing it.
struct OnboardingView: View {
    let onFinish: () -> Void

    @State private var step: OnboardingStep = .welcome
    @State private var permissions = PermissionsService.shared
    @Bindable private var appSettings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(step.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(MoraxTheme.textPrimary)
                Spacer()
                Text("\(step.rawValue + 1) / \(OnboardingStep.allCases.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(MoraxTheme.textMuted)
                    .accessibilityLabel("Étape \(step.rawValue + 1) sur \(OnboardingStep.allCases.count)")
            }

            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button("Passer l'accueil") { onFinish() }
                    .buttonStyle(.borderless)
                Spacer()
                if let previous = step.previous {
                    Button("Retour") { step = previous }
                }
                if let next = step.next {
                    Button("Continuer") { step = next }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Terminer") { onFinish() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 640, height: 560)
        .task { await permissions.refreshPermissions() }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome:
            VStack(alignment: .leading, spacing: 10) {
                Text("Morax Garage surveille votre Mac (processeur, mémoire, disque, réseau) et aide à libérer de l'espace en toute sécurité : les fichiers vont à la Corbeille, jamais sans votre confirmation.")
                Text("Tout se passe sur ce Mac. Les comptes externes (Claude, Higgsfield, OpenAI…) sont facultatifs et ne sont branchés que si vous le décidez.")
                Text("Ces quelques écrans prennent une minute. Vous pourrez tout changer plus tard dans les Réglages.")
                    .foregroundStyle(MoraxTheme.textSecondary)
            }
            .font(.body)
        case .fullDiskAccess:
            VStack(alignment: .leading, spacing: 10) {
                Text("Pour mesurer les caches et proposer un nettoyage, l'app doit lire les dossiers protégés de macOS. Sans cet accès, la télémétrie marche mais les analyses de disque restent partielles.")
                HStack(spacing: 8) {
                    Image(systemName: permissions.hasFullDiskAccess ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(permissions.hasFullDiskAccess ? .green : .orange)
                        .accessibilityHidden(true)
                    Text(permissions.hasFullDiskAccess ? "Accès complet au disque : accordé" : "Accès complet au disque : pas encore accordé")
                        .font(.headline)
                }
                Text("Réglages Système > Confidentialité et sécurité > Accès complet au disque : activez Morax Garage, puis revenez ici. macOS peut demander de relancer l'app.")
                    .font(.caption).foregroundStyle(MoraxTheme.textSecondary)
                HStack {
                    Button("Ouvrir Réglages Système") { permissions.openAllFilesSettings() }
                    Button("Revérifier") { Task { await permissions.refreshPermissions() } }
                }
            }
        case .menuBar:
            VStack(alignment: .leading, spacing: 10) {
                Text("Un mini cockpit dans la barre des menus affiche l'essentiel sans ouvrir la fenêtre.")
                Toggle("Afficher Morax Garage dans la barre des menus", isOn: $appSettings.menuBarEnabled)
                Toggle("Ouvrir Morax Garage à l'ouverture de session", isOn: $appSettings.launchAtLogin)
                Text("Les éléments affichés (RAM, réseau, température…) se choisissent dans les Réglages.")
                    .font(.caption).foregroundStyle(MoraxTheme.textSecondary)
            }
        case .accounts:
            VStack(alignment: .leading, spacing: 10) {
                Text("Branchez seulement ce que vous utilisez. Rien n'est obligatoire.")
                AccountsSettingsSection()
            }
        }
    }
}
