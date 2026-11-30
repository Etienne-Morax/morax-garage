import SwiftUI
import MoraxCockpitKit

/// Anthropic Admin API key and month-to-date billed spend (API customers only).
struct AnthropicCostsSettingsSection: View {
    @State private var adminKey = ""
    @State private var isSaving = false
    private var service = AnthropicCostsService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Anthropic API").font(.subheadline.weight(.semibold)).foregroundStyle(MoraxTheme.textPrimary)
            Text("Montant facturé depuis le 1er du mois, relevé chez Anthropic (`/v1/organizations/cost_report`). Pour les clients de l'API : une clé Admin API (`sk-ant-admin…`) d'une organisation Console est requise. Elle ne mesure pas l'abonnement Claude Pro/Max.")
                .font(.caption).foregroundStyle(MoraxTheme.textSecondary)
            HStack(spacing: 8) {
                SecureField("Clé Admin API Anthropic (sk-ant-admin…)", text: $adminKey)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Enregistrer et relever", action: save)
                    .disabled(isSaving)
            }
            if let error = service.lastError {
                Text(error).font(.caption).foregroundStyle(MoraxTheme.oxbloodRed)
            } else if let spend = service.spend {
                Text("Relevé OK : \((spend.balanceSpendUsd ?? spend.costUsd).formatted(.currency(code: "USD"))) ce mois-ci")
                    .font(.caption).foregroundStyle(MoraxTheme.textSecondary)
            }
        }
        .task {
            // Read off the main actor: a Keychain prompt must not freeze Settings.
            adminKey = await Task.detached { AnthropicAdminCredentials.read() ?? "" }.value
        }
    }

    private func save() {
        let key = adminKey
        isSaving = true
        Task {
            _ = await Task.detached { AnthropicAdminCredentials.write(key) }.value
            await service.refresh()
            if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                service.stopMonitoring()
            } else {
                service.startMonitoring()
            }
            isSaving = false
        }
    }
}
