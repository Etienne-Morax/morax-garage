# Changelog — Morax Garage

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

<a id="104"></a>
## [1.0.4] - 2026-11-29

### Added
- Liaison facultative avec Morax One dans les réglages (« Relier à Morax One ») : chaque nettoyage qui a déplacé des éléments vers la Corbeille compte comme un entretien du Mac dans Morax The Game. Seul le fait part (type, date, identifiant d'installation), jamais un chemin ni une taille. Connexion OAuth avec PKCE, jetons au trousseau, file d'envoi conservée entre deux lancements. Invisible tant qu'aucun Client ID Morax One n'est configuré, donc absente des builds publics.
- Bouton « Libérer l'espace » (tableau de bord et barre des menus) : supprime ce que les sessions Claude Code laissent derrière elles. Une analyse mesure d'abord, par catégorie, les dossiers de dépendances et de build ignorés par git dans les worktrees Claude en réserve ou inactifs depuis 24 h (node_modules, .next, .build…), le contenu des simulateurs iOS éteints, les versions remplacées de Claude Code qu'aucune session n'exécute et le DerivedData Xcode inactif. Rien ne part avant confirmation, et chaque élément est revérifié juste avant d'être supprimé ; les worktrees où une session ou un processus travaille sont laissés en place, ceux actifs dans les dernières 24 h ne sont proposés qu'en option. Ces éléments se régénèrent : ils sont supprimés définitivement pour libérer l'espace tout de suite, seule exception à la règle de la Corbeille.
- « Libérer l'espace » couvre aussi ce qu'un nettoyage manuel de disque plein a récupéré : dépendances et builds ignorés par git (node_modules, .build, .venv, venv, .pnpm-store…) des projets sans activité depuis 24 h (ceux actifs plus récemment en option), symboles d'appareils copiés par Xcode et inutilisés depuis 24 h, caches de téléchargement npm, uv, pip, Yarn, Go, CocoaPods, Homebrew et SwiftPM, anciens navigateurs Playwright, caches d'Aftershoot, Antigravity, CapCut, Camera Raw et des mises à jour Google, et, en option, aperçus Lightroom Classic et caches de session Capture One. Un cache n'est proposé que si son app est fermée, qu'aucun programme ne s'exécute depuis lui et qu'il n'a pas été modifié depuis une heure ; ces vérifications sont refaites juste avant la suppression. Un dossier de build qui contient une archive Xcode ou un .ipa est laissé en place.
- Carte Higgsfield : date de renouvellement du forfait (saisie dans les Réglages, le CLI ne la fournit pas) et prochaine recharge mensuelle des crédits, avec compte à rebours.

### Changed
- Premier lancement sur un Mac neuf : les compteurs IA (quotas Claude/Codex, Higgsfield, Muse) et l'onglet « Sync Photos » sont désactivés tant qu'ils n'ont pas été configurés sur ce Mac, au lieu de s'afficher en erreur. Un réglage déjà utilisé reste actif : URL du cockpit renseignée, CLI `higgsfield` ou `muse` installé, dossiers Sync Photos déjà enregistrés. Nouvel interrupteur « Afficher l'onglet Sync Photos » dans les Réglages.
- README : premier lancement (accès complet au disque, services facultatifs, « Ouvrir quand même » depuis macOS 15). `DISTRIBUTION.md` §7 décrit la vérification de mise à jour réelle.

<a id="103"></a>
## [1.0.3] - 2026-10-19

### Added
- Bouton « Caches récurrents » dans l'onglet Nettoyage : un clic scanne les caches qui se remplissent après chaque installation ou build (npm/npx, uv, pip, Yarn, Go, CocoaPods, SwiftPM, Homebrew, DerivedData Xcode, anciennes versions des navigateurs Playwright) et pré-coche ceux sans risque. Rien ne part à la Corbeille avant confirmation ; les caches de Xcode ne sont pas cochés tant que Xcode est ouvert.
- L'écran de fin du nettoyage rappelle que l'espace n'est libéré qu'une fois la Corbeille vidée, avec un bouton « Open Trash ».

<a id="102"></a>
## [1.0.2] - 2026-10-16

### Added
- Ajout de la bande « Compteurs IA » : quotas cockpit authentifiés, cache local, Keychain,
  cadrans Claude/Codex/Gemini et dépense DeepSeek sans pourcentage inventé.
- Correctifs : fraîcheur locale des relevés hors ligne, dépense DeepSeek basée sur le solde
  fournisseur lorsqu’elle existe, pastilles secondaires complètes et tests URLProtocol injectables.
- Releases signed with a Developer ID Application certificate, notarized by Apple and stapled, built locally or by `release.yml` once its signing secrets exist.

### Notes
- This is the first notarized build: macOS opens it without the quarantine workaround needed for 1.0.1.

<a id="101"></a>
## [1.0.1] - 2026-10-10

### Added
- Open-source release: the project is now public at https://github.com/Etienne-Morax/morax-garage.
- GitHub Releases: pushing a `v*` tag builds the universal DMG, its SHA-256 and the `release.json` manifest, and publishes them.
- Install from source with a single command (`scripts/install-from-source.sh`), without needing a prebuilt DMG.
- `scripts/upload_release.sh` to push the DMG to Morax One storage (no hardcoded project URL, key never printed).

### Changed
- Code cleanup across the sources and release scripts; release verification now also checks that the manifest `signedBy` and `stapled` fields match the actual signature.
- Release scripts no longer embed any Apple Team ID.

### Notes
- Release builds published on GitHub are ad-hoc signed and not notarized (`notarized: false`, `stapled: false`). On first launch, right-click the app and choose Open, or run `xattr -dr com.apple.quarantine "/Applications/Morax Garage.app"`.

<a id="100"></a>
## [1.0.0] - 2026-08-25

### Added
- Native macOS universal application (Apple Silicon `arm64` and Intel `x86_64`) for Mac maintenance and performance optimization.
- Comprehensive cache cleaner auditing DaVinci Resolve render caches, Lightroom previews, Xcode/developer build artifacts, and system caches.
- LaunchAgents and LaunchDaemons audit module to inspect and manage persistence items.
- Real-time CPU, RAM, and Disk telemetry dashboard with live visualization.
- Dedicated standalone MenuBar companion helper (`Morax Garage Menu.app`) for continuous system health monitoring.
- Integration-ready release packaging and manifest contract (§3.3) for Morax One hub distribution.
