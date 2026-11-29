# Audit multi-utilisateur — Morax Garage

Date : 2026-11-28, mis à jour le 2026-11-29 (« Xfield » = Higgsfield). Base : `main` à `7192e84` (version `VERSION` = 1.0.4), app `MoraxCockpit` + helper `MoraxCockpitMenu`.
Question : que faut-il pour qu'une personne quelconque installe le DMG et branche facilement son abonnement Claude, son compte « Xfield » (= **Higgsfield**, confirmé le 2026-11-29) et ses autres services ?
Aucune modification de code dans cet audit. Les numéros de ligne renvoient à `7192e84` (trois commits Higgsfield après `cb0cb79`, base de la première version).

---

## 1. Verdict

- **La partie système est déjà générique.** Télémétrie, nettoyage, SafetyGate, carte de stockage, modèles IA locaux, « Libérer l'espace » : tout part de `$HOME`, et les chemins absents sont simplement ignorés. Un inconnu peut s'en servir dès aujourd'hui, une fois l'accès complet au disque accordé.
- **Le volet « compteurs IA » ne marche que chez Etienne.** Les jauges Claude, ChatGPT/Codex, Gemini et DeepSeek ne viennent pas de l'app. Elles arrivent d'un serveur privé (`{URL}/api/usage/quotas`, en-tête `X-Internal-Key`). Ce serveur n'est dans aucun dépôt local : je ne l'ai trouvé ni dans `Projects/` ni dans `NAS-Homelab`, et la façon dont il obtient les données Claude n'a donc pas été vérifiée. Un nouvel utilisateur n'a pas de serveur, donc pas de jauge Claude, et l'app ne propose rien pour se connecter.
- **« Xfield » = Higgsfield (confirmé), déjà intégré via son CLI officiel.** Un inconnu peut le brancher aujourd'hui, mais le parcours a des trous : commande d'installation incohérente (forme courte, sans le tap) à deux endroits, bouton de connexion qui passe par AppleScript vers Terminal (probablement bloqué dans un build notarisé), carte active par défaut. Détail et correctifs en §4.2. xAI / Grok n'est pas intégré et passe en « plus tard » (§4.3).
- **Il n'y a ni onboarding, ni écran « Comptes ».** Trois cartes IA sont actives par défaut et s'affichent en erreur ou en « Désactivé » chez quelqu'un qui n'a rien configuré.
- **La distribution est saine mais en retard.** La dernière release publique (v1.0.3, 19/10) est bien signée Developer ID, notarisée et agrafée (`release.json` de la release). Le dépôt public a pourtant **92 commits de retard** sur `main`, et l'app ne se met pas à jour toute seule.

---

## 2. Ce qui est propre à la machine d'Etienne

| # | Élément | Où | Effet chez un autre utilisateur | Action |
|---|---|---|---|---|
| M1 | Flux quotas privé (Claude, Codex, Gemini, DeepSeek) | `UsageQuotaService.swift:120-134`, `AppSettings.swift:408-410` | Pas de jauge, carte « Configurez l'URL et la clé du cockpit » (`UsageQuotaCard.swift:38-39`) | Fournisseurs natifs (§4), flux privé relégué en « Avancé » |
| M2 | Racines Photo Sync `/Volumes/SSD/Photos` et `/Volumes/NAS` | `PhotoSync/PhotoSyncModels.swift:20-21` | Onglet « Sync Photos » toujours visible (`App/RootView.swift:6,98`), volumes « hors ligne » | Masquer l'onglet tant qu'aucune racine n'est choisie ; sélecteur de dossier au premier usage |
| M3 | Dossiers NAS exclus `restic-morax`, `#recycle`, `@eadir`… | `PhotoSync/PhotoSyncScanner.swift:22` | Sans effet, mais spécifique au NAS d'Etienne (Synology) | Rendre configurable ou documenter |
| M4 | Racine projets `~/Documents/Claude/Projects` | `Scanners/DevArtefactScanner.swift:26` | Ignorée si absente (filtre `:28`) ; pas de moyen d'ajouter ses propres dossiers | Liste de racines éditable dans Réglages |
| M5 | Variables d'environnement `MORAX_USAGE_COCKPIT_BASE_URL`, `MORAX_METAMUSE_*`, `MORAX_PHOTOSYNC_*` | `AppSettings.swift:408-434`, `PhotoSyncModels.swift:20-21` | Inopérantes : une app lancée depuis le Finder n'hérite pas de l'environnement du shell | Supprimer ou réserver aux tests |
| M6 | Script iMac qui recopie les réglages de ce Mac | `scripts/package_imac.sh:22-26,63-67` | Outil personnel, inutile pour un tiers | Garder hors de la doc publique |
| M7 | CI sur le runner auto-hébergé d'Etienne | `.github/workflows/ci.yml:26` | Pas de CI pour un contributeur externe sur le dépôt public | `release.yml:18` tourne déjà sur `macos-15` ; prévoir un CI public équivalent |
| M8 | Conventions Claude Code / Claude Desktop (versions dans `~/.local/share/claude/versions`, `git-worktrees.json` de l'app Claude) | `ClaudePurge/ClaudePurgeLocators.swift:13-14`, `ClaudePurge/ClaudeWorktreeLocator.swift:33` | Générique pour un utilisateur de Claude Code, mais repose sur des formats internes non documentés | Dégradation silencieuse si le format change (déjà le cas : absent = ignoré) ; à garder testé |
| M9 | Morax One (issuer Supabase, `morax.one`) | `MoraxOne/MoraxOneConfiguration.swift:16-18` | Invisible sans Client ID (bon comportement, cf. `DISTRIBUTION.md` §12) | RAS |
| M10 | Interface en français codé en dur, sans aucune localisation (0 `String(localized:)` / `.xcstrings`) | `Sources/MoraxCockpit/**` | Inutilisable pour un non-francophone ; mélange FR/EN (« Keep the menubar items position ») | Catalogue `Localizable.xcstrings` FR + EN |

Les dépôts `main` et `public/main` ne contiennent plus l'hôte tailnet ni les ID Meta que signalait `SECURITY_PRIVACY_AUDIT.md:55` (vérifié par `git grep`). Ce point est réglé.

**Outils locaux dont dépend l'app** (résolus par `Core/ToolRegistry.swift:58-90`, qui cherche dans `~/Library/Application Support/Morax Garage/bin`, Homebrew, `~/.local/bin`, `~/.cargo/bin`, npm et `PATH`) :

| Outil | Sert à | Absent → |
|---|---|---|
| `macmon` | Capteurs Apple Silicon | Repli Darwin/SMC, OK |
| `higgsfield` / `hf` | Crédits Higgsfield | État `cliUnavailable`, « CLI Higgsfield non détecté » (`Higgsfield/HiggsfieldCreditService.swift:126-128`) |
| `muse` | Tokens Meta Muse | « Dossier de sessions Muse introuvable — lancez `muse login`… » (`MetaMuse/MetaMuseService.swift:229`) |
| `ollama` | Désinstaller un modèle proprement | Repli Corbeille (`AIModels/AIModelInventory.swift:29-30`) |
| `rsync` (système), `git`, `xcrun simctl`, `brew`, `mo` (Mole) | Photo Sync, purge, vues Extras | Fonction concernée désactivée |

Le principe « ne jamais embarquer de binaire tiers » (`docs/architecture/morax-cockpit-spec.md:15`) reste juste. Il faut simplement que l'absence d'un outil s'affiche comme « non installé » avec la commande d'installation, et non comme une erreur.

---

## 3. Comment chaque intégration s'authentifie aujourd'hui

| Intégration | Mécanisme | Stockage | Nouvel utilisateur |
|---|---|---|---|
| Quotas Claude / Codex / Gemini / DeepSeek | Serveur privé, `GET {URL}/api/usage/quotas` + `X-Internal-Key` (`UsageQuotaService.swift:131-133`), https obligatoire sauf localhost (`:85-95`) | URL dans `UserDefaults` (`AppSettings.swift:127,262`), clé au Keychain `com.morax.garage.usage` / `internal-key` (`Usage/UsageQuotaCredentials.swift:4-5`) | **Rien à brancher.** Carte affichée par défaut (`AppSettings.swift:412`) |
| OpenAI (coûts API) | Clé admin d'organisation `sk-admin-…` → `GET api.openai.com/v1/organization/costs` (`Usage/OpenAICostsService.swift:19`) | Keychain, compte `openai-admin-key` (`UsageQuotaCredentials.swift:19`) | Fonctionne, saisie dans Réglages (`Settings/GeneralSettingsView.swift:207-225`). Le bon modèle à reproduire |
| Higgsfield (« Xfield ») | Le CLI officiel (OAuth 2.0 PKCE dans le navigateur, jeton dans le fichier d'identifiants local du CLI) : `higgsfield account status --json`, repli `workspace list --json` (`HiggsfieldCreditService.swift:133,204`). Bouton « Me connecter au compte » qui lance `higgsfield auth login` dans Terminal (`Dashboard/HiggsfieldCreditCard.swift:79,474-503`) | Rien côté app : la session appartient au CLI | Activé par défaut (`AppSettings.swift:418`). États déjà distincts : CLI absent, non authentifié, workspace requis (`Higgsfield/HiggsfieldModels.swift:4-14`) |
| Meta Muse | CLI `muse export` + lecture de `~/.local/share/muse/sessions` (`MetaMuseService.swift:53-62,166-168`) ; jauge d'abonnement **saisie à la main** (curseur, `GeneralSettingsView.swift:141-159`) car l'API n'accepte que le cookie navigateur (`MetaMuse/MetaMuseModels.swift:182-189`) | IDs projet/équipe dans `UserDefaults` | Activé par défaut (`AppSettings.swift:425`) : message d'erreur sans CLI |
| Morax One | OAuth 2.1 + PKCE via `ASWebAuthenticationSession` | Keychain, `isDeviceOnly` (`MoraxOne/MoraxOneSession.swift:64-66`) | Masqué sans Client ID |
| Mises à jour | `GET api.github.com/repos/Etienne-Morax/morax-garage/releases/latest`, notification seulement (`Services/UpdateService.swift:53-55,130`) | — | Fonctionne, mais n'installe rien |
| xAI / Grok | **Aucune** (seulement le filtre qui masque ces jauges, `UsageQuotaCard.swift:27-31`) | — | — (reporté, §4.3) |

**Problèmes transverses de stockage :**

1. **Le helper lit le Keychain lui aussi.** `MiniCockpitHUDView` instancie `UsageQuotaService.shared` et `HiggsfieldCreditService.shared` (`MiniCockpit/MiniCockpitHUDView.swift:9,11`). L'élément Keychain créé par l'app principale appartient à *son* ACL. Le helper, qui a une autre signature, déclenche donc sa propre invite d'accès.
2. **Les réglages ne sont pas partagés avec le helper.** Les deux apps utilisent `UserDefaults.standard` (`MoraxCockpitMenu/MoraxCockpitMenuApp.swift:27`) avec deux bundle IDs différents (`com.morax.garage` et `com.morax.garage.menu`, `scripts/build_app.sh:137,216`). L'URL du cockpit saisie dans l'app n'atteint donc pas le helper. Le script iMac contourne le problème en écrivant les deux domaines (`package_imac.sh:66-67`), mais un utilisateur du DMG n'a pas ce script.
3. **Les builds ad-hoc relancent les invites à chaque version.** Un build ad-hoc (`install.sh`, `install-from-source.sh`, une release sans secrets) change de signature à chaque compilation. Le Keychain redemande alors l'accès et TCC peut révoquer l'accès complet au disque. `KeychainSecret` n'utilise ni groupe d'accès ni le trousseau « data protection » (`Core/KeychainSecret.swift:18-20`).

---

## 4. Connecter ses comptes : options

### 4.1 Abonnement Claude

Trois sources possibles, qui ne donnent **pas** la même chose :

| Option | Ce qu'elle donne | Autorisé ? | Effort |
|---|---|---|---|
| **A. Transcriptions locales de Claude Code** (`~/.claude/projects/<projet>/<session>.jsonl`) | Tokens et modèles par session et par fenêtre de 5 h : une *estimation*, **pas** le pourcentage officiel du forfait | Oui : ce sont les données de l'utilisateur, lues en local. Mais Anthropic présente le format comme interne et susceptible de changer, et les champs de tokens ne sont pas documentés | M, fragile |
| **B. Statusline de Claude Code** : champs `rate_limits.five_hour.used_percentage`, `.resets_at`, `rate_limits.seven_day.used_percentage`, `.resets_at` | Le **pourcentage réel** des fenêtres 5 h / 7 j | Oui, interface documentée. Seulement pour Pro/Max/Ultra, après la première réponse de la session, et seulement pendant qu'une session tourne | M : demande d'ajouter, avec l'accord de l'utilisateur, une commande statusline dans `~/.claude/settings.json` qui écrit le JSON dans un fichier lu par l'app, en enchaînant l'éventuelle statusline existante |
| **C. Clé Admin API Anthropic** (`sk-ant-admin…`, en-tête `x-api-key`) → `GET /v1/organizations/usage_report/messages` et `/v1/organizations/cost_report`, ou les nouveaux `/v1/organizations/analytics/usage` et `/cost` (beta) | Dépense et tokens facturés par l'API, pas l'abonnement Pro/Max | Oui, API officielle. Pas disponible pour les comptes Console individuels | S (même schéma qu'OpenAI) |
| D. Réutiliser le jeton OAuth de Claude Code (Keychain « Claude Code-credentials ») ou proposer un « Se connecter avec Claude » | Le pourcentage officiel | **Interdit**, voir encadré | — |
| E. Garder le serveur privé (`/api/usage/quotas`) | Ce que le serveur sait calculer | Dépend de ce serveur, non audité | — (option « Avancé ») |

> **Ce qu'Anthropic autorise** (doc consultée le 2026-11-28, https://code.claude.com/docs/en/legal-and-compliance.md) : les développeurs tiers ne peuvent pas proposer la connexion Claude.ai dans leur app, ni collecter, stocker ou relayer les identifiants ou jetons de session Claude.ai. L'OAuth des forfaits Free/Pro/Max est réservé aux produits Anthropic. La voie officielle pour une app tierce est une clé API (Console). Le seul OAuth tiers documenté, « Claude Platform OAuth » (beta), sert à facturer l'usage à l'organisation du client : il ne connecte pas un abonnement individuel. Sources des options B et C : https://code.claude.com/docs/en/statusline.md, https://platform.claude.com/docs/en/manage-claude/admin-api.md, https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api.md. Ce n'est pas un avis juridique ; pour un usage commercial, Anthropic renvoie à son équipe commerciale.

**Recommandation.** Pour le forfait, utiliser B (seule source officielle du pourcentage), en opt-in explicite parce qu'elle touche la configuration Claude Code de l'utilisateur. Pour les clients API, utiliser C. Garder A comme repli « activité locale » libellé « estimation ». Ne jamais faire D. L'écran doit dire clairement qu'une estimation n'est pas le quota officiel : la carte actuelle refuse déjà d'inventer une jauge (`UsageQuotaCard.swift:44`), il faut garder cette règle.

### 4.2 « Xfield » = Higgsfield

Confirmé le 2026-11-29 : « Xfield » désigne **Higgsfield** (higgsfield.ai), pas xAI ni X. L'app le suit déjà par le CLI officiel, et c'est la bonne base : l'app ne voit jamais le jeton, la connexion se fait chez Higgsfield, dans le navigateur.

**Ce qui existe (vérifié dans le code et avec le CLI 1.1.24 installé sur ce Mac) :**

- Détection du binaire `higgsfield` ou `hf` par `ToolRegistry.detectHiggsfield()` (`Core/ToolRegistry.swift:122-137`), dans Homebrew, npm, `~/.local/bin` et `PATH` (`:58-83`).
- Connexion : `higgsfield auth login` lance un OAuth 2.0 PKCE dans le navigateur et range le jeton dans le fichier d'identifiants local du CLI. `auth logout` l'efface.
- Lecture : `account status --json` (crédits, forfait). Sans workspace sélectionné, repli en lecture seule sur `workspace list --json`, sans jamais exécuter `workspace set` pendant le polling (`HiggsfieldCreditService.swift:198-235`).
- États déjà séparés : `cliUnavailable`, `unauthenticated`, `workspaceRequired`, `timeout`, `stale`, `disabled` (`HiggsfieldModels.swift:4-14`). La date de renouvellement se saisit à la main, le CLI ne la donne pas (`GeneralSettingsView.swift:179-203`).

**Les trous du parcours pour un nouvel utilisateur :**

1. **La commande d'installation est incohérente.** Le service et `ToolRegistry` affichent `brew install higgsfield` (`HiggsfieldCreditService.swift:127`, `ToolRegistry.swift:135`), alors que la formule installée sur ce Mac vient du tap `higgsfield-ai/tap` : la commande sûre est `brew install higgsfield-ai/tap/higgsfield`. La forme courte ne marche que si ce tap est déjà ajouté ou si une formule du même nom existe dans homebrew-core (non vérifié). C'est la forme longue qu'affichent déjà les Réglages (`GeneralSettingsView.swift:1063`). Il faut une seule constante.
2. **Le bouton de connexion dépend d'AppleScript vers Terminal** (`HiggsfieldCreditCard.swift:474-503`). Dans un build Developer ID avec hardened runtime et sans entitlement `com.apple.security.automation.apple-events` (il n'existe aucun fichier `.entitlements`), l'envoi d'Apple Events est très probablement refusé. L'erreur est ignorée (`errorDict` n'est jamais lu) et l'app affiche quand même « Connexion lancée ». S'il passe, l'utilisateur voit en plus l'invite « Morax Garage veut contrôler Terminal », et le texte `NSAppleEventsUsageDescription` ne parle que de Finder et Pearcleaner (`build_app.sh:178-179`). **À vérifier sur la release notarisée.** La commande est aussi copiée dans le presse-papiers, ce qui sauve le cas d'échec si on le dit à l'utilisateur.
3. **La carte est active par défaut** (`AppSettings.swift:418`) et s'affiche en erreur chez quelqu'un qui n'utilise pas Higgsfield.
4. **La détection du CLI dans les Réglages et l'état de la carte sont deux chemins distincts.** Le parcours « installer → se connecter → choisir un workspace » n'apparaît nulle part d'un seul tenant.

**Parcours cible :**

| État (`AccountProvider`, §4.4) | Détection | Affichage et action |
|---|---|---|
| Non installé | `detectHiggsfield()` ne trouve rien | « Higgsfield CLI non installé ». Bouton « Copier la commande » avec `brew install higgsfield-ai/tap/higgsfield`, lien vers la page du CLI. Pas d'installation automatique, conformément au principe « pas de binaire tiers embarqué » |
| Non connecté | `account status` échoue avec un message d'authentification (`handleCliError`, `HiggsfieldCreditService.swift:264-271`) | Bouton « Se connecter » qui exécute `higgsfield auth login` **directement par `ProcessRunner`**, sans Terminal : le CLI ouvre lui-même le navigateur. Plus d'AppleScript, plus d'invite Automation. Puis attente du retour du processus et rafraîchissement, au lieu des deux relances à 4 s et 10 s. **À vérifier :** que `auth login` fonctionne sans TTY. Le retour OAuth passe par un port local (`--port`), ce qui le rend plausible. Sinon, garder Terminal mais par `open -a Terminal` avec un script `.command`, ou simplement copier la commande et le dire |
| Workspace requis | Message « workspace » du CLI | Sélecteur de workspace (existe déjà) ; `workspace set` uniquement sur action explicite, en prévenant que la sélection vaut aussi pour le terminal |
| Connecté | Crédits lus | Crédits, forfait, date de renouvellement saisie ; bouton « Déconnecter » qui lance `higgsfield auth logout` après confirmation |

**Règles :** ne jamais lire le fichier d'identifiants du CLI ni appeler `higgsfield auth token`. Le jeton reste au CLI, l'app ne le copie pas dans son Keychain. C'est la même logique que pour Claude (§4.1, option D interdite).

**Alternative par clé API.** Vérifié sur le CLI 1.1.24 (la version stable est 1.2.2) : pas de mode clé API. L'aide de `auth` ne propose que `login`, `logout` et `token`. `auth login` n'a qu'une option `--port` (port du retour OAuth en boucle locale), sans mode sans navigateur. Les variables d'environnement présentes dans le binaire (`HIGGSFIELD_CREDENTIALS_PATH`, `HIGGSFIELD_CONFIG_PATH`, `HIGGSFIELD_OAUTH_*`, `HIGGSFIELD_API_URL`…) règlent des chemins et des URL, pas une clé. **Non vérifié** : l'existence d'une API développeur Higgsfield à clé qui donnerait le solde de crédits du compte higgsfield.ai, et non un solde API séparé. Si c'est le cas, on pourrait ajouter un mode « clé API » au Keychain, sur le modèle d'OpenAI, pour qui ne veut pas installer le CLI. Sinon, le CLI reste la seule voie.

### 4.3 Autres services

| Service | Connexion cible |
|---|---|
| OpenAI | Déjà bon (clé admin au Keychain). Ajouter un état « Non connecté » explicite et un lien vers la page de création de clé |
| Codex / ChatGPT, Gemini, DeepSeek | Aujourd'hui seulement via le serveur privé. Même logique que Claude : fichiers locaux du CLI (`~/.codex`, déjà scanné pour l'espace disque : `SpaceAdvisor/CodexSpaceScanner.swift`) ou clé d'API officielle. Pas de réutilisation de jetons de session |
| Meta Muse | Garder CLI + saisie manuelle ; masquer la carte tant que `muse` est absent |
| Ollama / LM Studio | Rien à connecter (scan de fichiers) |
| xAI / Grok (**plus tard**) | Rien n'existe. Version minimale : clé API xAI au Keychain, validée par un appel en lecture seule. La dépense passerait par l'API de gestion/facturation d'xAI, qui demande une autre clé (endpoints **à vérifier**). Retirer alors le filtre `UsageQuotaCard.swift:27-31`. Un compte X (réseau social) par OAuth X n'a aucun usage dans l'app |
| Morax One | Garder le schéma actuel (masqué hors builds Morax One) |

### 4.4 Modèle commun proposé

1. **Un protocole `AccountProvider`** (id, nom, état `notInstalled / notConnected / connected / error(message)`, `connect()`, `disconnect()`, `test()`). Chaque carte du Dashboard lit cet état au lieu de deviner.
2. **Un écran « Comptes »** dans Réglages : une ligne par fournisseur, une pastille d'état, Connecter/Déconnecter/Tester, et un lien « où trouver ma clé ».
3. **Un onboarding au premier lancement** en trois écrans : accès complet au disque (avec lien vers Réglages Système), barre des menus oui/non, comptes à brancher (tous facultatifs). Aujourd'hui il n'y en a aucun.
4. **Tout désactivé par défaut.** Passer `usageQuotasEnabled`, `higgsfieldMonitoringEnabled` et `metamuseMonitoringEnabled` à `false` par défaut (`AppSettings.swift:412,418,425`). Une carte n'apparaît qu'une fois le fournisseur connecté ou son CLI détecté.
5. **Stockage partagé avec le helper.** Un App Group (`group.<TeamID>.com.morax.garage`) pour `UserDefaults(suiteName:)` et `kSecAttrAccessGroup` sur les éléments Keychain. Cela demande une signature Developer ID stable et des entitlements, qui n'existent pas encore (aucun fichier `.entitlements`). Plus simple encore : seule l'app principale lit les secrets, et le helper lit un instantané en cache (comme `usage-quotas.json`).

---

## 5. Distribution

| Sujet | État | Recommandation |
|---|---|---|
| Signature / notarisation | Release publique v1.0.3 : Developer ID, notarisée, agrafée. Pipeline complet (`DISTRIBUTION.md` §1-6, `release-verify.sh`) | Publier la 1.0.4 : 92 commits attendent sur `main`. `--deep` (`build_app.sh:261-264`) est déconseillé par Apple ; signer le helper puis l'app séparément |
| Sandbox | Pas de sandbox ni d'entitlements. Hardened runtime seulement en Developer ID (`build_app.sh:264`) | **Rester hors sandbox** : l'app lance `ps`, `rsync`, des CLI et lit tout `$HOME`. Distribution Developer ID, pas Mac App Store |
| Permissions TCC | `NSFullDiskAccessUsageDescription`, Downloads/Desktop/Documents, volumes amovibles, `NSAppleEventsUsageDescription`, `NSSystemAdministrationUsageDescription` (`build_app.sh:168-181`) ; détection FDA par sonde (`Services/PermissionsService.swift:221-237`) | Ne demander l'accès complet au disque que dans l'onboarding, pas au premier scan. Vérifier que les clés AppleEvents et SystemAdministration servent vraiment, sinon les retirer |
| Premier lancement | `README.md:98-102` conseille clic droit > Ouvrir ou `xattr` pour les builds ad-hoc | Depuis macOS 15, le clic droit > Ouvrir ne contourne plus Gatekeeper : il faut passer par Réglages > Confidentialité > « Ouvrir quand même ». Corriger le README, ou mieux, ne distribuer que des builds notarisés |
| Helper au démarrage | Option « Démarrer à l'ouverture de session » | Vérifier le passage par `SMAppService` et l'état affiché dans Réglages |
| Mises à jour | `UpdateService` notifie depuis GitHub sans installer. `DISTRIBUTION.md` §7 dit « aucun mécanisme de mise à jour » : c'est inexact (dérive doc) | Sparkle 2 (EdDSA, appcast sur GitHub Releases) pour le canal public ; Morax One reste maître de son canal. Ou, au minimum, un bouton « Télécharger » qui ouvre le DMG |
| Builds depuis les sources | Ad-hoc : invites Keychain et TCC à chaque mise à jour (§3) | Le dire dans le README |

---

## 6. Plan priorisé

**Lot 0 — rapide (≤ ½ journée, sans risque)**
1. Fournisseurs IA désactivés par défaut et cartes masquées tant qu'ils ne sont pas connectés : `AppSettings.swift:412,418,425`, `UsageQuotaCard.swift`, `HiggsfieldCreditCard.swift`, Dashboard.
2. Onglet « Sync Photos » masqué derrière un réglage : `App/RootView.swift:98`, `PhotoSyncModels.swift:20-21` (défauts vides).
3. README : instructions de premier lancement pour macOS 15 ; `DISTRIBUTION.md` §7 aligné sur `UpdateService`.
4. Publier la 1.0.4 notarisée sur `morax-garage`.

**Lot 1 — états propres et écran Comptes (2–3 j)**
5. Protocole `AccountProvider` + écran « Comptes » : nouveau `Settings/AccountsSettingsView.swift`, refonte de `GeneralSettingsView.swift:104-225`.
6. Détection des CLI (`ToolRegistry`) branchée sur `AccountProvider`. Higgsfield a déjà ses états (`HiggsfieldModels.swift:4-14`) : les reprendre tels quels et corriger la commande d'installation (`HiggsfieldCreditService.swift:127`, `ToolRegistry.swift:135`). Muse : créer les états « Non installé » / « Non connecté » avec la commande à lancer.
7. Racines de projets éditables : `DevArtefactScanner.swift:22-30` + Réglages.
8. Retrait des lectures d'environnement `MORAX_*` du code de production (`AppSettings.swift:408-434`).

**Lot 2 — vrais fournisseurs (3–5 j)**
9. Anthropic Admin API (coûts API) : nouveau `Usage/AnthropicCostsService.swift`, calqué sur `OpenAICostsService.swift`.
10. Jauge d'abonnement Claude via la statusline (option B, opt-in) : nouveau `Usage/ClaudeCodeRateLimitService.swift` + installateur de statusline réversible. Repli A libellé « estimation ».
11. « Xfield » = Higgsfield, parcours de §4.2 : connexion par `ProcessRunner` au lieu d'AppleScript (`HiggsfieldCreditCard.swift:474-503`), états Non installé / Non connecté / Workspace requis / Connecté dans l'écran Comptes, bouton Déconnecter. Avant : vérifier le bouton actuel sur la release notarisée, et si `auth login` tourne sans TTY. Mode clé API seulement si la plateforme développeur expose le solde (§4.2).
12. Serveur privé déplacé dans « Avancé » (fournisseur parmi d'autres).

**Lot 3 — structurel (1–2 semaines)**
13. Onboarding du premier lancement (FDA, barre des menus, comptes).
14. App Group + groupe d'accès Keychain partagés entre l'app et le helper (entitlements, `KeychainSecret.swift`, `AppSettings.init(defaults:)`).
15. Localisation FR/EN (`Localizable.xcstrings`).
16. Mises à jour Sparkle 2 et CI publique sur un runner GitHub hébergé.

**Plus tard** : xAI / Grok par clé API (§4.3).

---

## 7. Questions ouvertes

1. ~~« Xfield » : Higgsfield, xAI, ou les deux ?~~ **Réglé le 2026-11-29 : Higgsfield.** xAI / Grok passe en « plus tard ».
2. Le serveur `/api/usage/quotas` : où est-il, et comment obtient-il les quotas Claude ? Sans réponse, impossible de dire s'il est réutilisable pour d'autres utilisateurs.
3. Le public visé : utilisateurs de Morax One seulement, ou tout le monde (localisation EN, Sparkle) ?
