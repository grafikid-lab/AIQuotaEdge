<img src="docs/icon.png" width="112" alt="Icône d'AI Quota Edge">

# AI Quota Edge

Panneau natif macOS, collé au bord de l'écran (gauche, droite, ou en barre sous la barre des menus), qui affiche d'un coup d'œil la consommation de tes forfaits d'agents de code : Codex (ChatGPT), Claude Code, Antigravity, Copilot, Cursor et Mistral Vibe.

![Démonstration d'AI Quota Edge](docs/promo.gif)

Vidéos en haute définition (MP4) : [la présentation](docs/video/promo.mp4) (28 s) · [les quotas](docs/video/quotas.mp4) (40 s) · [les sessions](docs/video/sessions.mp4) (38 s)

<p>
<img src="docs/panel-top.png" width="560" alt="Le panneau en barre sous la barre des menus, bulle de Claude Code ouverte">
<img src="docs/settings.png" width="260" alt="Réglages en onglets : Services, Ouvrir, Sessions, Panneau, Général">
</p>

- Un anneau par service, aux couleurs de la marque ; survol : fenêtres 5 h et semaine, remise à zéro, coût de la semaine en équivalent API.
- Clic sur le nom : ouvre l'app du service. Glisser le panneau pour le déplacer le long du bord.
- Tout est lu en local ou par les CLI officielles ; l'app ne lit aucun jeton.

Configuration requise : macOS 14 ou plus récent, Mac Apple silicon (M1 et suivants).

## Installer

### Depuis la release (app compilée)
1. Télécharge `AIQuotaEdge.zip` dans la [dernière release](../../releases/latest), décompresse-le et glisse `AIQuotaEdge.app` dans `/Applications`.
2. L'app n'est pas notariée par Apple : au premier lancement, macOS indique qu'elle provient d'un développeur non identifié. Pour l'autoriser, ouvre **Réglages Système > Confidentialité et sécurité** et clique **Ouvrir quand même**, ou lance une fois dans le Terminal :
   ```
   xattr -dr com.apple.quarantine /Applications/AIQuotaEdge.app
   ```

### Depuis le code
```
./build-app.sh            # produit build/AIQuotaEdge.app
open build/AIQuotaEdge.app
./build-app.sh install    # copie dans /Applications (requis pour « ouvrir à l'ouverture de session »)
```
Seuls les Command Line Tools sont nécessaires (`xcode-select --install`), compilation directe par `swiftc`.

## Brancher chaque service
- **Codex** : CLI `codex` installée et connectée. L'app lui demande ses limites (`codex app-server`, méthode `account/rateLimits/read`) ; à défaut, elle lit le dernier relevé des sessions de `~/.codex`.
- **Claude Code** : CLI `claude` installée et connectée. L'app lui demande ses limites, les mêmes chiffres que `/usage`, par sa requête de contrôle `get_usage`, sans outil, sans MCP, sans hook et sans message au modèle. À défaut : l'historique de l'app Claude (icône de barre des menus active), puis `~/.claude/quota.log` si tu utilises le script [`scripts/claude-quota-statusline.sh`](scripts/claude-quota-statusline.sh), devenu facultatif.
- **Antigravity** : CLI `agy` installée et connectée.
- **Copilot** : CLI GitHub `gh` connectée (`gh auth login`) sur le compte qui a l'abonnement.
- **Cursor** : forfait et coût sur 7 jours ; Cursor n'enregistre pas ses limites sur le Mac.
- **Vibe** (Mistral) : app Vibe ou CLI `vibe` connectés. Forfait et tokens sur 7 jours ; le budget du forfait n'est connu que de l'app Vibe, par la connexion au compte Mistral, et n'est donc pas affiché.

Un service sans pourcentage lisible (Cursor, Vibe, ou Claude Code et Codex connectés par clé API, en paiement à l'usage) garde un anneau vide : sous l'anneau et dans la bulle, sa consommation de la semaine (coût en équivalent API, sinon tokens) remplace les fenêtres.

Chaque service se masque dans les réglages.

## Sources
| Service | Source | Fenêtres |
|---|---|---|
| Codex | `codex app-server` (`account/rateLimits/read`), au plus toutes les 3 min ; sinon `~/.codex/sessions` | 5 h, 7 j |
| Claude Code | `claude` (requête `get_usage`), au plus toutes les 3 min ; sinon historique de l'app Claude, puis `~/.claude/quota.log` | 5 h, 7 j |
| Antigravity | `agy usage --json` (CLI antigravity-cli) | 5 h, 7 j par groupe de modèles |
| Copilot | `gh api /copilot_internal/user` (compte connecté à `gh`), au plus toutes les 5 min | requêtes premium du mois |
| Cursor | forfait : clé `cursorAuth/stripeMembershipType` de `state.vscdb` (lecture seule) | aucune : limites non enregistrées sur le Mac |
| Vibe | forfait : champs `plan_name` et `plan_type` de `~/.vibe/whoami_cache.json` ; tokens : réponses du modèle dans les journaux de `~/.vibe/logs/session/unified` | aucune : budget connu du seul serveur Mistral ; clé API : limites de débit seulement |

Aucun jeton n'est lu par l'app : `claude` et `codex` utilisent leur propre connexion, et un échec espace les tentatives (jusqu'à 30 min). Une fenêtre dont l'heure de remise à zéro est passée s'affiche à 0 % avec « remis à zéro ». Une fenêtre épuisée l'emporte sur le réglage de l'anneau : semaine à 100 % et 5 h à 20 %, l'anneau montre 100 %. Le forfait n'est affiché que s'il est lu sur la machine. Connectés par clé API, Claude Code et Codex passent directement en « paiement à l'usage », sans reprendre d'anciens relevés de forfait.

## Coût de la semaine (équivalent API)
Estimation des tokens consommés depuis le début de la fenêtre hebdomadaire (remise à zéro moins 7 jours), au tarif API public. Le forfait ne facture pas ce montant ; il indique ce que la même consommation coûterait à l'API.
- Claude Code : messages assistant de `~/.claude/projects/**/*.jsonl`, dédoublonnés par id ; entrée, sortie, lecture cache, écriture cache 5 min et 1 h. Tarifs : page des prix de l'API Anthropic (Fable 5.2 8/40 $, Fable 5.1 et 5 10/50 $, Opus 5.5 4/20 $, Opus 5 5/25 $, Sonnet 5.5 et 5 2/10 $, Haiku 5.5 0,10/0,50 $ par MTok, et les modèles 4.x).
- Codex : écarts entre événements `token_count` cumulés, au modèle du `turn_context`. Tarifs : developers.openai.com/api/docs/pricing (gpt-6-astra 10/50 $, cache 1 $ ; gpt-6.3-astra 8/40 $, cache 0,40 $ ; gpt-6.2-sol 2/10 $, cache 0,10 $ ; gpt-5.6-luna 0,20/1,20 $, cache 0,02 $). `codex-auto-review` n'a pas de tarif public : non compté, la bulle affiche « partiel ».
- Cursor : réponses de `~/.cursor/projects/*/agent-transcripts` qui notent leurs tokens et leur date, regroupées par identifiant, sur les 7 derniers jours. Les modèles maison de Cursor (Composer) n'ont pas de tarif public : non comptés, « partiel ».
- Antigravity : générations des bases `~/.gemini/antigravity-cli/conversations/*.db` (CLI `agy`) et `~/.gemini/antigravity/conversations/*.db` (éditeur), ouvertes en lecture seule. Le format est interne à Google et non documenté ; les champs lus (entrée, sortie réflexion comprise, lecture cache, modèle, date) ont été recoupés avec `agy -p --output-format json`. Si la plupart des générations deviennent illisibles, la bulle affiche « tarif inconnu » plutôt qu'un chiffre faux. Tarifs : ai.google.dev/gemini-api/docs/pricing (Gemini 4 Neon 3/15 $, cache 0,15 $ ; Carbon 4/20 $, cache 0,20 $ ; Hydrogen 1,50/7,50 $, cache 0,075 $).
- Copilot : aucun compteur de tokens lisible en local, pas d'estimation.
- Vibe : tokens seulement, sur les 7 derniers jours (sessions archivées et sous-agents compris) ; total de chaque session commencée dans la période ; pour une session plus ancienne, Vibe ne datant pas chaque réponse, les segments de journal écrits dans la période. Le modèle choisi dans Vibe varie et n'a pas toujours de tarif public : pas de coût.

Les tarifs sont dans [`Resources/prices.json`](Resources/prices.json) (dollars par million de tokens, plus des alias de noms de modèles). L'app livre sa copie et, si « Garder les prix à jour » est actif, télécharge une fois par jour la version publiée ici pour chiffrer les nouveaux modèles sans attendre une version de l'app. Une liste invalide est ignorée. Pour ajouter un modèle : modifier ce fichier, changer `updated`, pousser.

## Sessions ouvertes
Un anneau en tête de colonne, découpé en une part par session ouverte, compte au centre les sessions qui **t'attendent** : elles ont fini leur tour depuis moins de 2 h. Parts orange : t'attend ; turquoise : au travail ; grises : inactives. Panneau rentré, un repère orange reste visible tant qu'une session t'attend. Au survol, la liste montre chaque session avec un point d'état (orange : t'attend, turquoise : travaille, cercle vide : inactive), son nom, son dossier et le service. Chaque ligne commence par le logiciel (harness) où tourne la session, reconnu à ses processus parents, puis l'agent s'il diffère (« PhpStorm Air · Claude Code · dossier ») ; un clic l'y ouvre :

| Logiciel | Un clic ouvre |
|---|---|
| Claude Code (app Claude), Codex (app ChatGPT) | la session (`claude://code/continue`, `codex://threads/…`) ; un fil Codex lancé dans un terminal fermé depuis se rouvre aussi dans l'app Codex |
| PhpStorm Air (et les autres IDE JetBrains) | la fenêtre du projet (Air n'offre aucun lien vers l'onglet d'une session) |
| herdr | le volet de l'agent (`herdr agent focus`), puis le terminal qui affiche herdr ; si aucune fenêtre n'affiche herdr, il est rouvert dans le dernier terminal où il tournait (Ghostty ou Terminal) |
| Terminal, iTerm2 | l'onglet de la session (macOS demande une fois l'autorisation de piloter l'app) |
| Terminal d'un éditeur (PhpStorm, VS Code, Cursor, Zed) | la fenêtre du projet |
| Antigravity (éditeur) | l'app |
| Vibe (app) | la session (`lechat://code/<id>`) ; une session du CLI `vibe` est listée tant que le CLI tourne, et s'ouvre comme une session de terminal |
| Autre app (Ghostty, Warp…) | l'app |

Ouvrir une session qui t'attend la fait passer en inactive. Un clic sur l'anneau des sessions épingle la liste ouverte. Une punaise garde une session en tête ; « + N autres » déplie la liste (20 au plus, avec défilement). Réglages : seulement les sessions en travail et en attente, et durée pendant laquelle une session inactive reste listée (2 h à 3 jours). En tête de liste, une pastille par logiciel filtre les sessions (même choix que dans les réglages). Réglages, onglet Sessions, section « Afficher les sessions de » : une case par logiciel (Codex, Claude Code, Antigravity et Vibe d'office, les autres dès leur première session) masque ses sessions ; « Règles personnelles » ouvre `~/Library/Application Support/AIQuotaEdge/hosts.json`, où chacun nomme un logiciel non reconnu et dit comment l'ouvrir :

```json
{ "hosts": [
  { "match": "wezterm", "name": "WezTerm" },
  { "match": "dev.zed.Zed", "name": "Zed", "open": "folder" },
  { "match": "com.exemple.monapp", "name": "Mon app", "open": "monapp://open?path={folder}" }
] }
```

`match` se cherche dans le chemin des processus parents ou l'identifiant de leur app ; `open` vaut `app` (défaut), `folder`, `none`, ou un lien avec `{folder}`, `{session}`, `{name}`. Jamais de commande shell, ni de lien `file:`.


Sources, lues en local et en lecture seule (formats internes, non documentés) :
- Claude Code (CLI, app Claude, éditeurs) : fiches `~/.claude/sessions/<pid>.json` des processus en vie (nom, dossier, état `busy` ou `idle`).
- Codex : fils récents de `~/.codex/state_5.sqlite` (hors `codex exec` et sous-agents), état tiré du dernier `task_started`, `task_complete` ou `turn_aborted` du journal du fil.
- Antigravity : conversation la plus récente du dossier de chaque `agy` interactif en cours, et conversations de l'éditeur s'il est ouvert ; au travail si sa base a été écrite dans la dernière minute.

État exact quand l'hôte le donne : herdr (`herdr agent list`, dont « permission » quand l'agent attend une autorisation). Ailleurs, l'état « bloquée sur une permission » n'est enregistré par aucun outil ; une telle session apparaît « au travail » (Codex : inactive après 15 min sans écriture). Les sessions cloud ne sont pas sur le Mac. Réglage « Masquer les noms et les dossiers » pour les partages d'écran.

## Usage
- Survol d'un anneau : bulle de détail (5 h, semaine, coût de la semaine).
- Glisser le noir du panneau vers le haut ou le bas : déplace le panneau le long du bord (la bulle ouverte suit ; position gardée, même réglage que « Hauteur »). En haut, la barre se glisse de gauche à droite (réglage « Position ») ; sa bulle et la liste des sessions descendent sous l'anneau, et rentrée elle ne laisse qu'une bande de repères sous la barre des menus (sous l'encoche si la barre des menus est masquée).
- Clic sur un anneau, sur le nom du service ou sur l'icône à côté : ouvre l'app associée (ChatGPT, Claude, Antigravity, github.com/settings/copilot, Cursor par défaut ; modifiable dans les réglages).
- Roue dentée ou icône de la barre de menus : réglages, en cinq onglets. **Services** : services affichés, couleurs, groupe Antigravity, ce que montre l'anneau. **Ouvrir** : l'app ouverte par chaque service. **Sessions** : liste des sessions et logiciels affichés. **Panneau** : bord (gauche, haut ou droite), hauteur ou position, taille, rentrée auto, pause huile (rappel de pause où le panneau se liquéfie, désactivé par défaut). **Général** : fréquence de lecture, mises à jour, ouverture à la connexion.
- `AIQuotaEdge --update` : cherche et installe la dernière version publiée.
- `AIQuotaEdge --icon <dossier>` : redessine l'icône en PNG (16 à 1024 px) ; `iconutil` en fait `Resources/AppIcon.icns`.
- `AIQuotaEdge --promo <sortie.mp4>` : regénère la vidéo de présentation (valeurs de démonstration, ffmpeg requis).
- `AIQuotaEdge --snapshot <dossier>` : rend le panneau et les réglages en PNG (vérification sans permission d'écran). Avec `AIQUOTAEDGE_SNAPSHOT_REEL=1`, ajoute dans `<dossier>/reel` des scènes du panneau avec des valeurs de démonstration et des sessions d'exemple, base des vidéos de `docs/video/`.

## Mises à jour

Réglages, onglet Général, section « Mises à jour » : version installée, recherche automatique (une fois par jour, désactivable) et bouton « Rechercher ». Quand une version plus récente est publiée, le bouton « Mettre à jour et relancer » apparaît, et le menu de la barre l'annonce.

L'installation ne se fait que sur clic. L'app lit la dernière release de ce dépôt sur l'API GitHub, télécharge `AIQuotaEdge.zip` et `AIQuotaEdge.zip.sha256`, refuse l'archive si l'empreinte ne correspond pas, vérifie l'identifiant du paquet, la version et la signature, remplace l'app à son emplacement puis la relance. Les réglages sont conservés. Connexions réseau de l'app elle-même : ces requêtes à GitHub et la liste des prix. Les limites passent par `claude`, `codex`, `agy` et `gh`, avec leurs propres connexions.

En ligne de commande : `AIQuotaEdge --update`.

La version 1.0 n'a pas ce mécanisme : télécharge une fois la 1.1 à la main, les suivantes s'installeront d'un clic.

Publier une version : changer `VERSION`, puis

```bash
./build-app.sh zip
gh release create v$(cat VERSION) build/AIQuotaEdge.zip build/AIQuotaEdge.zip.sha256
```

## Limites connues
- Copilot passe par une API interne de GitHub (`copilot_internal`), qui peut changer sans préavis.
- Le curseur main pendant le glisser utilise une fonction privée de macOS (`CGSSetConnectionProperty`) ; si elle disparaît, la flèche reste affichée.
- Les glyphes sont des évocations dessinées, pas les logos officiels. Les noms de services appartiennent à leurs propriétaires ; ce projet n'est affilié à aucun d'eux.

## Licence
MIT, voir [LICENSE](LICENSE).
