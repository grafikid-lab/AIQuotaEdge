# Design : AI Quota Edge

Monde imposé par la capture fournie : une goutte d'encre noire accrochée au bord de l'écran, d'où sortent les détails.

## Matière
- Encre du panneau : `#090A0A` (sRGB 0.035/0.035/0.04). Pas de bordure, pas de verre.
- Fusion organique : formes noires fondues par flou (`goo` = 14 pt × échelle) puis seuil alpha 0.5. Toutes les jonctions (colonne / lèvre de bord / bulle / liste des sessions) deviennent des congés concaves. Ne jamais dessiner un congé à la main.
- Ombre : noir 45 %, rayon 18 pt, décalage 10 pt vers le bas, 4 pt vers l'intérieur de l'écran.

## Géométrie (pt, × échelle)
- Colonne 88 de large, rayon 30, collée au bord ; lèvre de bord 14 de large qui dépasse de 56 en haut et en bas.
- Rangée 90 ; anneau 56, trait 5, piste blanc 11 %, arc à bouts ronds partant de midi.
- Bulle 246 × 124, recouvre la colonne de 34, rayon 28, centrée sur l'anneau survolé. Échelle par défaut 90 %.
- Anneau des sessions en tête de colonne (rangée 90), filet blanc 9 % de 36 de large sous lui, puis les services.
- Réglages : roue 13 pt, blanc 42 %, au pied de la colonne (rangée 34) ; plus de disque séparé.

## Colors
Restreinte : encre + blanc + une couleur par service, uniquement sur l'arc et le repère rentré.
- Couleurs de marque (modifiables) : Codex violet `#A78BFA`, Claude Code orange saumon `#D97757`, Antigravity dégradé du logo `#EA4335` → `#FBBC04` → `#34A853` → `#4285F4` étalé sur la longueur de l'arc (bleu `#4285F4` pour les accents et en couleur unie), Copilot vert GitHub `#3FB950` (logo noir et blanc), Cursor blanc `#F2F2F2` (logo noir). Choisir une couleur unie pour Antigravity coupe le dégradé ; bouton « Dégradé » pour revenir.
- Texte principal blanc ; secondaire `#9E9EA8` (contraste > 7:1 sur l'encre).

## Typography
SF Pro système. Pourcentage sous l'anneau 14 semibold chiffres tabulaires ; bulle : nom 13,5 semibold, chiffres 20 semibold (approche -0.3), coût 13 semibold, légendes 10 medium. L'icône d'ouverture prend la couleur du service. Espace fine insécable avant `%`.

## Components
- **Colonne** : une rangée par service actif, anneau puis pourcentage dessous. Un clic sur l'anneau ouvre l'app du service (main pointée au survol de l'anneau, main ouverte sur le reste du noir).
- **Anneau** (`UsageRing`) : piste blanc 11 %, arc de la couleur du service, bouts ronds, départ à midi, longueur minimale 1,2 % pour rester visible à 0. Glyphe au centre à 44 % du diamètre, atténué à 35 % si la donnée manque. Sous l'anneau : `…` en lecture, `—` si indisponible.
- **Bulle** (`DetailBubble`) : en-tête (nom + forfait + icône d'ouverture, le tout cliquable), deux colonnes 5 h / 7 j avec compte à rebours ou « remis à zéro », ligne de coût « ≈ X $ cette semaine » (Cursor : « sur 7 jours », sous le message de limites non lisibles) (« partiel » si un modèle n'a pas de tarif, « Coût non disponible » sinon), pied « Mesuré il y a… » (Antigravity : « Gemini · mesuré… », le groupe suivi passe en pied pour laisser le forfait dans l'en-tête). Le nom ne se tronque jamais. Survol de l'en-tête : nom souligné de la couleur du service, icône pleine, curseur main. Chargement : mêmes colonnes avec « — » atténué, pied « Lecture en cours… », sans saut de mise en page à l'arrivée des données.
- **Glisser vertical** : prise sur tout le noir de la colonne et la lèvre (hors réglages et bulle), seuil 4 pt, curseur main ouverte au survol et fermée dès le clic, la bulle reste ouverte et suit le panneau, panneau borné à la zone visible de l'écran.
- **Anneau des sessions** (`SessionRingMark`) : même taille que les anneaux de service, découpé en une part par session ouverte (24 au plus) : orange `#F5A524` t'attend, turquoise `#2DD4BF` travaille, blanc 22 % inactive ; au centre le nombre qui t'attend (21 semibold, orange, gris à 0) ; dessous « t'attendent » en orange, ou « N ouvertes » en gris. Survol : la liste des sessions sort de la colonne comme la bulle (292 de large, lignes de 38 : point d'état, nom, dossier, service, âge). Ces deux couleurs d'état ne servent qu'aux sessions. Ligne : « logiciel (harness) · agent s'il diffère · dossier » ; à droite l'âge, ou « permission » en orange quand herdr dit que la session attend une autorisation.
- **Bouton réglages** : roue `gearshape` 13 pt, blanc 42 %, au pied de la colonne ; secondaire, on ne règle pas tous les jours. Pressé : fond blanc 12 %, échelle 0,94.
- **Repères rentrés** : capsule 3 × 18 de la couleur du service par rangée, et une capsule orange en tête tant qu'une session t'attend ; visibles seulement quand le panneau est rentré dans le bord.
- **Réglages** : `Form` natif groupé (Services, Ouvrir depuis la bulle, Anneau, Position, Actualisation, Système), apparence système, aucune couleur propre hors les pastilles de service.

## Mouvement
Un seul geste signature : la bulle s'extrude de la colonne comme une goutte (ressort 0.42 s, amortissement 0.8) et glisse d'une rangée à l'autre (0.38 s, 0.88). Son contenu se pose 100 ms après : fondu, flou 4 pt qui se dissipe, échelle 0,97 vers 1 ancrée côté colonne (0.26 s) ; il sort en 80 ms. Rentrée au bord : ressort 0.45 s.

Retours de survol, tous discrets (enum `Motion`) : l'anneau visé grossit de 6 % et les autres passent à 62 % d'opacité ; un seul surlignage glisse d'une ligne de session à l'autre, comme dans un menu macOS ; la roue des réglages s'éclaire ; la flèche « ouvrir » se remplit et avance d'un pas. Les chiffres changent en roulant (`numericText`). Sorties plus rapides que les entrées, aucun rebond visible.

« Réduire les animations » (Accessibilité) : fondus de 0.15 s seulement, sans échelle, flou ni déplacement.

## Glyphes
Dessinés au trait blanc (`Marks.swift`), évocations géométriques et non logos officiels : fleur à six maillons (Codex), étoile à douze rayons (Claude), arche sur deux pieds (Antigravity), lunettes de pilote (Copilot), cube isométrique (Cursor).

## Liste des sessions
Clic sur l'anneau des sessions : la liste reste épinglée ouverte (punaise dans son en-tête pour la libérer) et le panneau ne rentre plus dans le bord ; survoler un anneau de service montre sa bulle par-dessus. Chaque ligne commence par l'icône de l'app du logiciel (herdr : `Resources/herdr.png`), le point d'état en pastille dans son coin. En tête, un filtre : une pastille par logiciel (glyphe et nombre de sessions), éteinte quand le logiciel est masqué ; même réglage que « Afficher les sessions de ». L'anneau des sessions n'a plus de légende : le nombre au centre suffit. Une session en travail respire très lentement (3 s), point et segment, sans attirer l'œil. Une punaise à droite de chaque ligne, dans sa propre zone (visible au survol, ou toujours si épinglée), garde la session en tête de liste. « + N autres » déplie la liste en accordéon : jusqu'à 20 sessions qui défilent dans la même hauteur, « Réduire » la replie.
