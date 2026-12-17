<img src="docs/icon.png" width="112" alt="Icône d'AI Quota Edge">

# AI Quota Edge

Panneau natif macOS, collé au bord de l'écran, qui affiche d'un coup d'œil la consommation de tes forfaits d'agents de code : Codex (ChatGPT), Claude Code, Antigravity, Copilot et Cursor.

![Démonstration d'AI Quota Edge](docs/promo.gif)

[Vidéo en haute définition (MP4)](docs/promo.mp4)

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
- **Codex** : rien à faire, les sessions de `~/.codex` suffisent.
- **Claude Code** : Claude Code ne transmet ses quotas qu'à la statusline. Installe [`scripts/claude-quota-statusline.sh`](scripts/claude-quota-statusline.sh) (dépendance : `jq`) et déclare-le dans `~/.claude/settings.json` :
  ```json
  "statusLine": { "type": "command", "command": "sh /chemin/vers/claude-quota-statusline.sh" }
  ```
  Il écrit `~/.claude/quota.log` quand les pourcentages changent. Pour garder ta statusline actuelle, indique-la dans `AIQUOTAEDGE_NEXT` : `"command": "AIQUOTAEDGE_NEXT=$HOME/.claude/statusline.sh sh /chemin/vers/claude-quota-statusline.sh"`.
- **Antigravity** : CLI `agy` installée et connectée.
- **Copilot** : CLI GitHub `gh` connectée (`gh auth login`) sur le compte qui a l'abonnement.
- **Cursor** : seul le forfait est lisible ; la consommation n'est pas enregistrée sur le Mac.

Chaque service se masque dans les réglages.

## Sources
| Service | Source | Fenêtres |
|---|---|---|
| Codex | `~/.codex/sessions/**/*.jsonl`, dernier `rate_limits` | 5 h, 7 j |
| Claude Code | `~/.claude/quota.log` écrit par la statusline (voir plus haut) | 5 h, 7 j |
| Antigravity | `agy usage --json` (CLI antigravity-cli) | 5 h, 7 j par groupe de modèles |
| Copilot | `gh api /copilot_internal/user` (compte connecté à `gh`), au plus toutes les 5 min | requêtes premium du mois |
| Cursor | forfait seul, clé `cursorAuth/stripeMembershipType` de `state.vscdb` (lecture seule) | aucune : consommation non enregistrée sur le Mac |

Aucun jeton n'est lu par l'app. Une fenêtre dont l'heure de remise à zéro est passée s'affiche à 0 % avec « remis à zéro ».

## Coût de la semaine (équivalent API)
Estimation des tokens consommés depuis le début de la fenêtre hebdomadaire (remise à zéro moins 7 jours), au tarif API public. Le forfait ne facture pas ce montant ; il indique ce que la même consommation coûterait à l'API.
- Claude Code : messages assistant de `~/.claude/projects/**/*.jsonl`, dédoublonnés par id ; entrée, sortie, lecture cache, écriture cache 5 min et 1 h. Tarifs : doc API Anthropic (Opus 5.5 4/20 $, Fable 5.2 8/40 $, Opus 5 5/25 $, Sonnet 5.5 2/10 $, Haiku 5.5 0,10/0,50 $ par MTok).
- Codex : écarts entre événements `token_count` cumulés, au modèle du `turn_context`. Tarifs : developers.openai.com/api/docs/pricing (gpt-6.3-astra 8/40 $, cache 0,40 $ ; gpt-5.6-luna 0,20/1,20 $, cache 0,02 $). `codex-auto-review` n'a pas de tarif public : non compté, la bulle affiche « partiel ».
- Antigravity, Copilot, Cursor : aucun compteur de tokens lisible en local, pas d'estimation.
Les tarifs sont dans `Sources/AIQuotaEdge/Cost.swift` (`Pricing`).

## Usage
- Survol d'un anneau : bulle de détail (5 h, semaine, coût de la semaine). Clic sur l'anneau ou sur l'épingle : la bulle reste ouverte.
- Glisser le noir du panneau vers le haut ou le bas : déplace le panneau le long du bord (la bulle ouverte suit ; position gardée, même réglage que « Hauteur »). Un clic sans mouvement épingle toujours la bulle.
- Clic sur le nom du service (ou l'icône à côté) : ouvre l'app associée (ChatGPT, Claude, Antigravity, github.com/settings/copilot, Cursor par défaut ; modifiable dans les réglages).
- Roue dentée ou icône de la barre de menus : réglages (bord, hauteur, taille, rentrée auto, couleurs, services, fréquence).
- `AIQuotaEdge --update` : cherche et installe la dernière version publiée.
- `AIQuotaEdge --icon <dossier>` : redessine l'icône en PNG (16 à 1024 px) ; `iconutil` en fait `Resources/AppIcon.icns`.
- `AIQuotaEdge --promo <sortie.mp4>` : regénère la vidéo de présentation (valeurs de démonstration, ffmpeg requis).
- `AIQuotaEdge --snapshot <dossier>` : rend le panneau et les réglages en PNG (vérification sans permission d'écran).

## Mises à jour

Réglages, section « Mises à jour » : version installée, recherche automatique (une fois par jour, désactivable) et bouton « Rechercher ». Quand une version plus récente est publiée, le bouton « Mettre à jour et relancer » apparaît, et le menu de la barre l'annonce.

L'installation ne se fait que sur clic. L'app lit la dernière release de ce dépôt sur l'API GitHub, télécharge `AIQuotaEdge.zip` et `AIQuotaEdge.zip.sha256`, refuse l'archive si l'empreinte ne correspond pas, vérifie l'identifiant du paquet, la version et la signature, remplace l'app à son emplacement puis la relance. Les réglages sont conservés. Ces requêtes vers GitHub sont les seules connexions réseau de l'app.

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
