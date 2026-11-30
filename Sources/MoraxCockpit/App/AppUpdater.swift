import AppKit
import Sparkle
import MoraxCockpitKit

/// Owns in-app updates. When the bundle carries a real Sparkle public key, Sparkle checks,
/// downloads and installs updates, always asking first. Otherwise (placeholder key, `swift
/// run`) the GitHub release check of `UpdateService` stays in charge. Only one of the two
/// ever schedules checks, so the user never gets two prompts for one release.
@MainActor
final class AppUpdater {
    static let shared = AppUpdater()

    private let sparkle: SPUStandardUpdaterController?

    var usesSparkle: Bool { sparkle != nil }

    private init(bundle: Bundle = .main) {
        let key = bundle.object(forInfoDictionaryKey: SparkleUpdatePolicy.publicKeyInfoKey) as? String
        sparkle = SparkleUpdatePolicy.isUsablePublicKey(key)
            ? SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
            : nil
    }

    /// Called once at launch with the user's update setting.
    func start(frequency: UpdateCheckFrequency) {
        guard let sparkle else {
            UpdateService.shared.checkOnLaunchIfNeeded(frequency: frequency)
            return
        }
        // Info.plist sets SUEnableAutomaticChecks, so Sparkle never asks its own
        // "check automatically?" question: the Settings value decides.
        sparkle.startUpdater()
        apply(frequency)
    }

    /// Pushes a changed Settings value to Sparkle's scheduler.
    func apply(_ frequency: UpdateCheckFrequency) {
        guard let updater = sparkle?.updater else { return }
        let schedule = SparkleUpdatePolicy.schedule(for: frequency)
        updater.automaticallyChecksForUpdates = schedule.automaticallyChecks
        updater.updateCheckInterval = schedule.checkInterval
    }

    /// "Rechercher les mises à jour…" in the app menu.
    func checkForUpdates() {
        if let sparkle {
            sparkle.checkForUpdates(nil)
            return
        }
        Task {
            let info = await UpdateService.shared.checkForUpdates(manual: true)
            Self.present(info)
        }
    }

    /// Without Sparkle the check can only point at the download page.
    private static func present(_ info: UpdateInfo) {
        let alert = NSAlert()
        alert.messageText = info.isUpdateAvailable
            ? String(localized: "Une nouvelle version est disponible")
            : String(localized: "Mises à jour")
        alert.informativeText = info.message
        if info.isUpdateAvailable, let url = info.releaseNotesURL {
            alert.addButton(withTitle: String(localized: "Ouvrir la page de téléchargement"))
            alert.addButton(withTitle: String(localized: "Plus tard"))
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(url)
            }
        } else {
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runModal()
        }
    }
}
