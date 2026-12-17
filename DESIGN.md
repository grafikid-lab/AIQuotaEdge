# Design : AI Quota Edge

Monde imposé par la capture fournie : une goutte d'encre noire accrochée au bord de l'écran, d'où sortent les détails.

## Matière
- Encre du panneau : `#090A0A` (sRGB 0.035/0.035/0.04). Pas de bordure, pas de verre.
- Fusion organique : formes noires fondues par flou (`goo` = 14 pt × échelle) puis seuil alpha 0.5. Toutes les jonctions (colonne / lèvre de bord / bulle / bouton réglages) deviennent des congés concaves. Ne jamais dessiner un congé à la main.
- Ombre : noir 45 %, rayon 18 pt, décalage 10 pt vers le bas, 4 pt vers l'intérieur de l'écran.

## Géométrie (pt, × échelle)
- Colonne 88 de large, rayon 30, collée au bord ; lèvre de bord 14 de large qui dépasse de 56 en haut et en bas.
- Rangée 90 ; anneau 56, trait 5, piste blanc 11 %, arc à bouts ronds partant de midi.
- Bulle 246 × 124, recouvre la colonne de 34, rayon 28, centrée sur l'anneau survolé. Échelle par défaut 90 %.
- Bouton réglages : disque 50 sous la colonne, écart 12 (le flou crée le col).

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
- **Bouton réglages** : roue `gearshape` 19 pt dans le disque ; pressé : fond blanc 12 %, échelle 0,94.
- **Repères rentrés** : capsule 3 × 18 de la couleur du service par rangée, visible seulement quand le panneau est rentré dans le bord.
- **Réglages** : `Form` natif groupé (Services, Ouvrir depuis la bulle, Anneau, Position, Actualisation, Système), apparence système, aucune couleur propre hors les pastilles de service.

## Mouvement
Un seul geste signature : la bulle s'extrude de la colonne comme une goutte (ressort 0.42 s, amortissement 0.78) et glisse d'une rangée à l'autre (0.38 s). Le texte de la bulle apparaît 120 ms après. Rentrée au bord : ressort 0.45 s.

## Glyphes
Dessinés au trait blanc (`Marks.swift`), évocations géométriques et non logos officiels : fleur à six maillons (Codex), étoile à douze rayons (Claude), arche sur deux pieds (Antigravity), lunettes de pilote (Copilot), cube isométrique (Cursor).
