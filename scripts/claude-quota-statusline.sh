#!/bin/sh
# Statusline Claude Code minimale pour AI Quota Edge.
# Claude Code envoie un JSON sur l'entrée standard ; ce script en extrait les quotas
# (rate_limits.five_hour / seven_day) et ajoute une ligne à ~/.claude/quota.log
# quand les pourcentages changent. C'est ce fichier que lit AI Quota Edge.
#
# Installation : voir README, section « Claude Code ». Dépendance : jq.
# Garder ton statusline actuel : AIQUOTAEDGE_NEXT=/chemin/vers/ton/statusline.sh
# (il reçoit le même JSON et son affichage remplace celui de ce script).

input=$(cat)
log="$HOME/.claude/quota.log"

if command -v jq >/dev/null 2>&1; then
  fields=$(printf '%s' "$input" | jq -r '[
      (.rate_limits.five_hour.used_percentage // null | if . == null then "null" else (round | tostring) end),
      (.rate_limits.five_hour.resets_at // "" | tostring),
      (.rate_limits.seven_day.used_percentage // null | if . == null then "null" else (round | tostring) end),
      (.rate_limits.seven_day.resets_at // "" | tostring)
    ] | join("\t")' 2>/dev/null)
  five=$(printf '%s' "$fields" | cut -f 1)
  seven=$(printf '%s' "$fields" | cut -f 3)
  if [ -n "$fields" ] && { [ "$five" != "null" ] || [ "$seven" != "null" ]; }; then
    last=$(tail -n 1 "$log" 2>/dev/null | cut -f 2,4)
    now=$(printf '%s\t%s' "$five" "$seven")
    if [ "$last" != "$now" ]; then
      [ -s "$log" ] || printf 'timestamp\tfive_hour_pct\tfive_hour_resets_at\tseven_day_pct\tseven_day_resets_at\n' >> "$log"
      printf '%s\t%s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$fields" >> "$log"
    fi
  fi
fi

if [ -n "${AIQUOTAEDGE_NEXT:-}" ] && [ -x "$AIQUOTAEDGE_NEXT" ]; then
  printf '%s' "$input" | "$AIQUOTAEDGE_NEXT"
else
  model=$(printf '%s' "$input" | jq -r '.model.display_name // empty' 2>/dev/null)
  printf '%s' "${model:-Claude}"
  [ -n "${five:-}" ] && [ "$five" != "null" ] && printf ' · 5 h %s %%' "$five"
  [ -n "${seven:-}" ] && [ "$seven" != "null" ] && printf ' · 7 j %s %%' "$seven"
  printf '\n'
fi
