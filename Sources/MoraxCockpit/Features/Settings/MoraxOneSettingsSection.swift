import AuthenticationServices
import SwiftUI
import MoraxCockpitKit

/// Optional Morax One link. Only shown when the build or the user defaults carry a
/// Morax One client id; public builds never display it.
struct MoraxOneSettingsSection: View {
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    private var service = MoraxOneService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Morax One").font(.headline).foregroundStyle(MoraxTheme.textPrimary)
            Text("Chaque nettoyage terminé peut compter comme un entretien du Mac dans Morax The Game. Seul ce fait part vers Morax One, avec ses heures et un identifiant propre à ce Mac : aucun chemin, aucune taille, aucun contenu.")
                .font(.caption).foregroundStyle(MoraxTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            content
            if let message = service.connectionMessage {
                Text(message).font(.caption).foregroundStyle(MoraxTheme.textSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MoraxTheme.surface)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MoraxTheme.border, lineWidth: 1))
    }

    @ViewBuilder
    private var content: some View {
        switch service.state {
        case .unavailable:
            EmptyView()
        case .disconnected:
            Button("Relier à Morax One") { connect() }
        case .connecting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Liaison en cours…").font(.caption).foregroundStyle(MoraxTheme.textSecondary)
            }
        case .connected(let email):
            connectedContent(email: email)
        }
    }

    private func connectedContent(email: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(email.map { "Relié à Morax One (\($0))." } ?? "Relié à Morax One.")
                .font(.subheadline).foregroundStyle(MoraxTheme.textPrimary)
            if service.pendingCount > 0 {
                Text(pendingText).font(.caption).foregroundStyle(MoraxTheme.textSecondary)
            }
            HStack {
                Text("Déconnecter efface la session et les entretiens en attente sur ce Mac.")
                    .font(.caption).foregroundStyle(MoraxTheme.textMuted)
                Spacer()
                Button("Déconnecter") { Task { await service.disconnect() } }
            }
        }
    }

    private var pendingText: String {
        service.pendingCount == 1
            ? String(localized: "1 entretien en attente d'envoi.")
            : String(localized: "\(service.pendingCount) entretiens en attente d'envoi.")
    }

    private func connect() {
        let session = webAuthenticationSession
        Task {
            await service.connect { url in
                // Shared browser session (not ephemeral): an open morax.one sign-in is reused.
                try await session.authenticate(
                    using: url,
                    callbackURLScheme: MoraxOneConfiguration.callbackScheme,
                    preferredBrowserSession: .shared
                )
            }
        }
    }
}
