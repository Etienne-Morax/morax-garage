import AppKit
import SwiftUI
import MoraxCockpitKit

/// Lets the user choose the folders scanned for code projects (build output,
/// dependencies, Claude worktrees) instead of a fixed list of usual folders.
struct ProjectRootsSettingsSection: View {
    @State private var paths: [String] = []
    @State private var isCustomized = false

    private let store = ProjectRootsStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dossiers de projets").font(.headline).foregroundStyle(MoraxTheme.textPrimary)
            Text("Dossiers où chercher vos projets de code : dépendances, dossiers de build et worktrees Claude proposés au nettoyage et à « Libérer l'espace ».")
                .font(.caption).foregroundStyle(MoraxTheme.textSecondary)

            if paths.isEmpty {
                Text("Aucun dossier : les projets de code ne sont pas analysés.")
                    .font(.caption).foregroundStyle(MoraxTheme.textMuted)
            }
            ForEach(paths, id: \.self) { path in
                HStack(spacing: 8) {
                    Image(systemName: FileManager.default.fileExists(atPath: path) ? "folder" : "folder.badge.questionmark")
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .accessibilityHidden(true)
                    Text(displayPath(path))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MoraxTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Retirer") { remove(path) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Retirer \(displayPath(path))")
                }
            }

            HStack {
                Button("Ajouter un dossier…") { addFolder() }
                if isCustomized {
                    Button("Revenir aux dossiers habituels") { resetToBuiltIn() }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MoraxTheme.surface)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MoraxTheme.border, lineWidth: 1))
        .onAppear(perform: reload)
    }

    private func reload() {
        paths = store.paths
        isCustomized = store.isCustomized
    }

    private func remove(_ path: String) {
        store.save(paths.filter { $0 != path })
        reload()
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Ajouter")
        guard panel.runModal() == .OK else { return }
        store.save(paths + panel.urls.map(\.path))
        reload()
    }

    private func resetToBuiltIn() {
        store.reset()
        reload()
    }

    private func displayPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
