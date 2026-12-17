# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos (application native AppKit + SwiftUI ; hors des références ios/android)

## Stack

Swift 6.4 / SwiftUI dans un NSPanel, Swift Package compilé avec les Command Line Tools (pas de Xcode complet). Rust proposé puis écarté par l'utilisateur : Rust absent de la machine, et le dessin natif via objc2 triplait le code.

## Users

Un développeur seul, sur son Mac, qui alterne plusieurs agents de code sous forfait : Codex (ChatGPT Plus), Claude Code (Claude Max), Antigravity (Google AI Pro), et suit aussi Copilot et Cursor. Il veut savoir d'un coup d'œil lequel a encore de la marge avant de lancer une tâche longue.

## Product Purpose

Afficher en permanence, en bord d'écran, la part consommée de chaque forfait sur la fenêtre courte (5 h) et la fenêtre hebdomadaire, avec l'heure de remise à zéro. Réussite : choisir le bon agent sans ouvrir aucun site ni CLI.

## Positioning

Lit les quotas là où les outils les écrivent déjà sur la machine (journaux Codex, journal de quota du statusline Claude Code) plutôt que de demander des clés API.

## Operating Context

- Codex : `~/.codex/sessions/**/*.jsonl`, événements `token_count` avec `rate_limits.primary` (300 min) et `secondary` (10080 min), `used_percent`, `resets_at`.
- Claude Code : `~/.claude/quota.log`, écrit par `~/.claude/statusline.sh` (TSV : timestamp, five_hour_pct, five_hour_resets_at, seven_day_pct, seven_day_resets_at). Mis à jour seulement quand Claude Code tourne.
- Antigravity : `agy usage --json`, la CLI s'authentifie elle-même.
- Copilot : `gh api /copilot_internal/user` (API interne de GitHub, peut changer), `gh` s'authentifie lui-même.
- Cursor : forfait seul, aucune consommation lisible en local.

## Capabilities and Constraints

- Forfaits à prix fixe : pas de montants en euros, des pourcentages.
- Données en lecture seule ; aucune donnée envoyée par AIQuotaEdge lui-même ; agy et gh interrogent leurs propres services.
- Une donnée périmée (fenêtre dont l'heure de réinitialisation est passée) doit se lire comme telle.

## Brand Commitments

Design imposé par l'utilisateur : capture d'un panneau noir organique collé au bord, anneaux de progression colorés autour du logo de chaque service, pourcentage sous l'anneau, bulle de détail qui sort du panneau au survol, bouton réglages rond.

## Product Principles

1. Lisible en une seconde, sans clic.
2. Ne jamais afficher un chiffre faux avec assurance : périmé ou indisponible se voit.
3. Discret : ne vole ni le focus ni les clics hors de sa forme.
