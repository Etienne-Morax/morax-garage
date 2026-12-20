# Changelog — Morax Garage

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

<a id="107"></a>
## [1.0.7] - 2026-12-20

### Fixed
- **Télémétrie GPU et puissance native sur Apple Silicon (M1 à M6, dont M5 / M5 Pro / M5 Max)** : l'application ne masque plus les jauges **Charge GPU (%)** et **Puissance (W / GPU W)** derrière « macmon requis » lorsqu'aucun binaire `macmon` n'est installé ou lorsqu'une ancienne version de `macmon` plante sur M5.
- Lecture directe sans `sudo` via `IOReport` et les compteurs `AppleCLPC` (contournant le gel d'`Energy Model` sur macOS 27), complétée par la puissance système (`PSTR`), les températures et les ventilateurs lus dans `AppleSMC`.
- Compatibilité `macmon` 0.10–0.12+ pour M5 (`cpu_tiers`, `cpu_scaled_ratio`, `cpu_active_ratio`, `chip_power`, `gpu_frequency_mhz`) et repli natif GPU lorsqu'un échantillon `macmon` omet le taux GPU.
- Correction de `NativeGpuSampler` (1,0 % lu en `Double`/`NSNumber` n'est plus interprété comme 100 %), ajout des clés de repli `Renderer Utilization %` / `Tiler Utilization %` et de la classe `AGXAccelerator` pour `NativeGpuSampler` et `GpuProcessSampler`.

### Improved
- Mise à l'échelle dynamique du tableau de bord sur les fenêtres étroites et intermédiaires (`DashboardScaleMetrics`), permettant une fenêtre plus compacte sans débordement.
- Le Mini Cockpit affiche désormais la puissance GPU en watts lorsque la fréquence n'est pas disponible.

<a id="106"></a>
## [1.0.6] - 2026-12-15

### Fixed
- Chaque jauge de forfait évalue désormais sa propre fraîcheur (`observedAt` > 120 min ou reset dépassé) sans marquer les forfaits voisins comme périmés.
- Le bouton Rafraîchir du tableau de bord actualise aussi les quotas de forfaits IA et les limites d'abonnement Claude.

### Changed
- Nettoyage de code mort et d'un asset inutilisé.

<a id="105"></a>
## [1.0.5] - 2026-11-29

### Mise à jour depuis 1.0.4
- La 1.0.4 n'a pas Sparkle : téléchargez la 1.0.5 une fois depuis la page des releases et remplacez l'app. Les versions suivantes arriveront dans l'app.
- Si vous aviez installé `Morax Garage Menu.app` depuis le DMG 1.0.4, vous pouvez la supprimer de Applications : le mini cockpit est dans Morax Garage (Réglages, « Afficher Morax Garage dans la barre des menus »).

### Added
- Mises à jour dans l'app avec Sparkle 2 : Morax Garage > « Rechercher les mises à jour… » ou Réglages > À propos. Sparkle télécharge la nouvelle version, vérifie sa signature EdDSA et demande avant de l'installer. Le réglage « Vérifier les mises à jour » fixe la fréquence. Les releases publiques joignent un `appcast.xml` signé.
- L'app parle anglais sur un Mac réglé dans une autre langue que le français (catalogue `Localizable.xcstrings`, langue source français). Toute l'interface est traduite (tableau de bord, Gain d'espace, Storage Map, compteurs IA, mini cockpit, guide) ; les dates suivent la langue du Mac. Les analyses gardées en cache restent dans leur langue jusqu'au prochain scan. Le choix se fait par Mac ou par app (Réglages Système > Général > Langue et région > Applications). `scripts/l10n/update-localizations.sh` remet le catalogue à jour depuis le code.
- Accueil au premier lancement en 4 étapes (présentation, accès complet au disque avec son état en direct, barre des menus, comptes facultatifs). Chaque étape se passe ; « Revoir l'accueil » dans Réglages > À propos le relance.
- Jauge d'abonnement Claude (Pro, Max, Ultra) : limites officielles 5 h et 7 jours lues dans la ligne d'état de Claude Code (`rate_limits`). Désactivée par défaut ; l'activer dans Réglages > Comptes demande votre accord, modifie `~/.claude/settings.json` (copie gardée), conserve votre ligne d'état et n'enregistre que ces limites, en local. Aucune connexion Claude.ai ni aucun jeton n'est utilisé. « Désactiver » remet la ligne d'état d'avant.
- Dépense de l'API Anthropic ce mois-ci (clients de l'API) : clé Admin API (`sk-ant-admin…`) au trousseau, relevé par `/v1/organizations/cost_report`, carte sur le tableau de bord et ligne « Anthropic API » dans Réglages > Comptes. Elle ne mesure pas l'abonnement Claude Pro/Max.
- Les dépenses OpenAI et Anthropic relevées avec vos clés admin s'affichent même sans le serveur de quotas.
- Réglages > « Dossiers de projets » : choisir les dossiers où chercher les projets de code (nettoyage des builds et dépendances, « Libérer l'espace »), au lieu d'une liste fixe. Tant que la liste n'est pas modifiée, les dossiers habituels présents sur le Mac sont utilisés.
- Réglages > « Comptes » : une ligne par compte externe (Higgsfield, Meta Muse, OpenAI API, serveur de quotas) avec son état (Non installé, Non connecté, Connecté, Erreur) et l'action qui fait avancer : copier la commande d'installation, se connecter (le CLI ouvre le navigateur depuis le Terminal), se déconnecter (`higgsfield auth logout`) ou retirer la clé OpenAI du trousseau. L'app ne garde aucun jeton de session.

### Changed
- Le DMG public ne contient plus que `Morax Garage.app` (avec le lien Applications et le LISEZ-MOI). Le mini cockpit de la barre des menus est dans l'app elle-même ; l'app séparée `Morax Garage Menu` n'est plus distribuée par le DMG, car les mises à jour Sparkle ne l'auraient jamais mise à jour. Les builds depuis les sources l'installent toujours.
- Une release non notarisée ne publie pas d'`appcast.xml` : la mise à jour dans l'app ne propose que des DMG notarisés.
- L'app de la barre des menus (Morax Garage Menu) suit les réglages de l'app principale (URL du serveur de quotas, éléments affichés, marge disque…) au lieu de garder les siens. Elle n'ouvre plus le trousseau : elle affiche les quotas que l'app principale a mis en cache, sans seconde demande d'accès.
- Réglages > À propos affiche la vraie version de l'app au lieu de « 1.0.0 ».
- Le serveur de quotas auto-hébergé (`/api/usage/quotas`) passe dans Compteurs IA > « Avancé », replié tant qu'aucun serveur n'est configuré. Sa carte n'apparaît que si elle est activée et qu'une URL de serveur est renseignée.
- Les Réglages lisent les clés du trousseau hors du fil principal : une demande d'accès au trousseau ne fige plus la fenêtre.
- Compilation depuis les sources : Xcode 26.6 (Swift 6.3) ou plus récent est requis. Swift 6.1 (Xcode 16) plante en compilant le build release ; `install-from-source.sh` le refuse désormais avec un message clair. Le workflow de release tourne sur `macos-26` avec le Xcode le plus récent de l'image.

### Fixed
- Le bouton « Me connecter au compte » de la carte Higgsfield ouvre la connexion dans le Terminal par un script `.command`, sans AppleScript : une app notarisée ne pouvait pas piloter le Terminal et affichait pourtant « Connexion lancée ». Sans Terminal, la commande est copiée et l'app le dit.
- La commande d'installation du CLI Higgsfield affichée partout est `brew install higgsfield-ai/tap/higgsfield`.

### Removed
- Les variables d'environnement `MORAX_USAGE_COCKPIT_BASE_URL`, `MORAX_METAMUSE_PROJECT_ID`, `MORAX_METAMUSE_TEAM_ID` et `MORAX_PHOTOSYNC_*` ne sont plus lues : une app ouverte depuis le Finder ne les recevait pas. Tout se règle dans les Réglages.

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
