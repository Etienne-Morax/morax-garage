<p align="center">
  <img src="Logo/Morax-mecanic.png" alt="Morax Garage" width="160">
</p>

<h1 align="center">Morax Garage</h1>

<p align="center">
  A native macOS cockpit for system telemetry, safe disk cleanup of creative-work caches, and AI API usage.
</p>

Morax Garage is a SwiftUI app for macOS 14+ that shows what your Mac is doing (CPU, GPU, memory pressure, disk, network, temperatures) and helps you reclaim disk space from DaVinci Resolve, Lightroom, Capture One and developer build artefacts. Every deletion goes through a safety layer and moves files to the Trash instead of removing them, with one exception you trigger yourself: the « Libérer l'espace » purge deletes what rebuilds on its own (Claude Code session leftovers, idle projects' build output, tool and app caches), after showing what it will remove. A menu bar companion shows a compact "mini cockpit" at a glance.

<p align="center">
  <img src="docs/screenshots/mini_cockpit/mini_cockpit_expanded.png" alt="Mini cockpit, expanded" width="420">
  <img src="docs/screenshots/mini_cockpit/mini_cockpit_compact.png" alt="Mini cockpit, compact" width="260">
</p>

## Features

- **Live telemetry dashboard**: CPU (per-cluster topology), GPU, real memory pressure (`kern.memorystatus_level`), swap, disk volumes, network throughput, temperatures and top resource-consuming apps, rendered as automotive-style gauges with short in-memory history. Apple Silicon sensors are read through [macmon](https://github.com/vladkens/macmon) when available, with a Darwin fallback.
- **Cleanup and cache**: scanners for DaVinci Resolve (render cache, optimised media, proxies, gallery stills, logs), Lightroom and Capture One caches, developer artefacts (`node_modules`, build output, Rust `target`, Python virtualenvs, Xcode DerivedData), app and browser caches, installers (`.dmg`, `.pkg`), and Claude Code leftovers. Items are classified by risk tier: safe, rebuild cost, destructive, blocked.
- **« Libérer l'espace » (rebuildable leftovers)**: one button on the dashboard and in the menu bar measures, by category, what rebuilds or downloads again on its own: git-ignored dependency and build folders (`node_modules`, `.next`, `.build`, `.venv`…) in Claude worktrees kept in reserve or idle for 24 hours and in git projects under your usual project folders idle for 24 hours (recently active ones are opt-in), content of shut-down iOS simulators (`xcrun simctl erase`), Xcode device symbols unused for 24 hours, superseded Claude Code versions no session still runs, idle Xcode DerivedData, package-manager download caches (npm, uv, pip, Yarn, Go, CocoaPods, Homebrew, SwiftPM) and old Playwright browsers, a short list of app caches (Aftershoot, Antigravity, CapCut, Camera Raw, Google updates) and, opt-in, Lightroom Classic previews and Capture One session caches. Nothing goes before you confirm; folders a session or process works in, caches of open apps and build folders holding an `.xcarchive` or `.ipa` are left alone. These items rebuild on their own, so they are deleted for good to free the space at once: the only exception to the Trash rule.
- **SafetyGate**: every candidate path is checked before it can be touched. It refuses denylisted system paths, the home and filesystem roots, symlinks that escape the scan root, Resolve project data, photo-app master data, and cloud-synced containers, and it enforces item-count and batch-size caps. Cleanup moves items to the Trash through a staging service.
- **Storage map**: treemap view of where disk space goes, with an inspector.
- **AI API usage monitoring** (off until you set it up, see [First launch](#first-launch)): Higgsfield credit gauge (via the `higgsfield` CLI), Meta Muse session token usage (via the `muse` CLI and local logs), OpenAI and Anthropic API organisation costs (admin API keys stored in the Keychain), and optional Claude/Codex quota cards fed by a self-hosted endpoint you configure.
- **AI models inventory**: lists locally installed model files and lets you uninstall them.
- **Photo sync**: tracks photo projects across Mac, SSD and NAS and copies them with `rsync`. The tab is hidden until you turn it on in Settings.
- **Menu bar mini cockpit**: built into the app (turn it on in Settings or during onboarding), with a compact Liquid-Glass HUD and configurable menu bar readouts (RAM, network, disk, temperature, swap alert). Builds from source also install a standalone helper, `Morax Garage Menu`; the public DMG ships only `Morax Garage.app`.
- **Extras**: persistence audit (launch agents and login items), installed applications view, environment view, Homebrew view, an embedded terminal for the [Mole](https://github.com/tw93/Mole) CLI, a permissions checker (Full Disk Access), and a demo mode with a built-in guide.

## Requirements

- macOS 14 (Sonoma) or later, Apple Silicon or Intel
- On Intel Macs (for example a 2019+ iMac), macmon is not used: temperatures and fan speed come from the SMC, telemetry samples every 3 s instead of 1.5 s, and power is not measured
- To build: Xcode 26.6 (Swift 6.3) or later. Xcode 16 (Swift 6.1) crashes compiling the release build

## Install

### a) Download the DMG

Get the latest `.dmg` from [GitHub Releases](https://github.com/Etienne-Morax/morax-garage/releases/latest) and drag **Morax Garage** to Applications.

Releases signed with a Developer ID and notarized by Apple open normally. If a release is ad-hoc signed (its release notes say so), macOS blocks the first launch. On macOS 15 and later, right-click > **Open** no longer gets past this: open the app once, then go to **System Settings > Privacy & Security** and click **Open Anyway**. You can also clear the quarantine flag:

```bash
xattr -dr com.apple.quarantine "/Applications/Morax Garage.app"
```

The app is also available through the Morax One platform download.

### b) One-line install from source

```bash
curl -fsSL https://raw.githubusercontent.com/Etienne-Morax/morax-garage/main/scripts/install-from-source.sh | bash
```

Read the script before piping it to a shell. It needs Xcode 26.6 (Swift 6.3) or later.

### c) Manual

```bash
git clone https://github.com/Etienne-Morax/morax-garage.git
cd morax-garage
scripts/install.sh
```

This builds universal (`arm64` + `x86_64`) bundles and installs them into `/Applications`.

Builds from source are ad-hoc signed and get a new signature on every build, so after each update macOS may ask again for Keychain access and may drop Full Disk Access.

## First launch

1. **Full Disk Access.** Scans of protected folders need it. Grant it in **System Settings > Privacy & Security > Full Disk Access**, then quit and reopen the app. The **Permissions** view in Settings shows whether it is active.
2. **Menu bar (optional).** Turn on the menu bar items and the mini cockpit in **Settings**.
3. **Optional services.** Telemetry and cleanup work without any account. The AI counters and Photo Sync start turned off on a Mac where they were never set up. Turn on only what you use, in **Settings**:
   - **Higgsfield**: install the CLI (`brew install higgsfield-ai/tap/higgsfield`), run `higgsfield auth login`, then turn on Higgsfield credit tracking.
   - **Meta Muse**: install the `muse` CLI and run `muse login`, then turn on the Muse counter.
   - **OpenAI API costs**: paste an organisation admin key (`sk-admin-…`). It is stored in the Keychain.
   - **Claude / Codex / Gemini quota cards**: need a self-hosted endpoint (URL and key) that you run yourself. Without one, leave this card off.
   - **Sync Photos**: turn on the tab, then choose the Mac, SSD and NAS folders in it.

## Build and test

```bash
swift build            # debug build
swift build -c release # release build
swift test             # unit tests
scripts/build_app.sh   # signed .app bundles in dist/
scripts/package_imac.sh # DMG for an Intel iMac, with an installer that applies this Mac's connection settings
```

Maintainer release flow (signing, notarization, DMG, manifest): [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md). Architecture notes: [docs/architecture](docs/architecture/).

## Privacy

Telemetry, scans and cleanup history stay on your Mac. Morax Garage has no analytics and no crash reporting. Network access is limited to features you enable:

- **OpenAI costs**: calls `https://api.openai.com/v1/organization/costs` with an admin key you provide, stored in the macOS Keychain.
- **Usage quotas**: calls an endpoint you configure in Settings, sending an internal key (Keychain) in an `X-Internal-Key` header. Only `https` is accepted, or `http` to localhost.
- **Higgsfield and Meta Muse**: read through their own local CLIs; the app makes no direct request.
- **Tool installers**: the Environment view lists install commands for missing tools (for example the official Homebrew installer from `raw.githubusercontent.com`); these are shown to you, not run silently.
- **Morax One link** (builds distributed by Morax One only; hidden and inactive in public builds): after you link your Morax One account in Settings (OAuth with PKCE in your browser), each cleanup that moved items to the Trash sends one fact to `https://morax.one/api/signals/self`: the type `mac.maintained`, its time, and an id built from a random per-install identifier and the cleanup start time. No path, file name or size is sent. Tokens stay in the macOS Keychain; disconnecting removes them along with any unsent facts.

Scanning protected folders requires Full Disk Access, which you grant in System Settings. The security review is in [docs/internal/audits/SECURITY_PRIVACY_AUDIT.md](docs/internal/audits/SECURITY_PRIVACY_AUDIT.md). To report a vulnerability see [SECURITY.md](SECURITY.md).

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

[MIT](LICENSE) © 2026 Etienne Moreau

## En français

Morax Garage est une application macOS native (macOS 14+) de télémétrie système, de nettoyage sécurisé des caches de travail créatif (DaVinci Resolve, Lightroom, Capture One, artefacts de développement) et de suivi de consommation d'APIs IA. Les suppressions passent par `SafetyGate` et déplacent les fichiers vers la Corbeille, à une exception près que vous déclenchez vous-même : le bouton « Libérer l'espace » supprime définitivement, après analyse et confirmation, ce qui se régénère seul (dépendances et builds des worktrees Claude et des projets inactifs, simulateurs éteints, symboles d'appareils, anciennes versions de Claude Code, caches d'outils de dev et d'apps). Un mini cockpit s'affiche dans la barre des menus.

Installation : téléchargez le DMG depuis les [Releases](https://github.com/Etienne-Morax/morax-garage/releases/latest). Une release notarisée s'ouvre directement. Si une release est signée ad hoc, macOS bloque le premier lancement : depuis macOS 15, le clic droit > Ouvrir ne suffit plus, il faut aller dans Réglages Système > Confidentialité et sécurité > « Ouvrir quand même » (ou `xattr -dr com.apple.quarantine "/Applications/Morax Garage.app"`). Vous pouvez aussi lancer `scripts/install.sh` après un `git clone`.

Premier lancement : accordez l'accès complet au disque (Réglages Système > Confidentialité et sécurité). Les compteurs IA (Higgsfield, Muse, OpenAI, quotas Claude) et l'onglet Sync Photos sont désactivés tant qu'ils n'ont pas été configurés sur ce Mac : activez ce dont vous vous servez dans les Réglages. Pour Higgsfield : `brew install higgsfield-ai/tap/higgsfield` puis `higgsfield auth login`. Compilation : `swift build` ; tests : `swift test`. Licence MIT.
