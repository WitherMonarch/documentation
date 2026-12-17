#!/usr/bin/env bash
# Status-line helper: prints the /opsec level as an icon, three dots and a label.
# Colours from larp/gradient.sh (opsec's offset is 2): 0 grey, 1-3 palette wave, 4 (secret max) rainbow.
# Lit dots and the label share one wave (dots at positions 0, 2, 4; label from 6); unlit dots are grey.
# Level 2 splits the colours: dots in red-orange shades, "OPSEC:" red-orange leaning red, "HARDENED" in the
# level's full red-orange -> red -> purple-red palette.
state="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles/opsec"
source "$HOME/.claude/skills/larp/level.sh"
source "$HOME/.claude/skills/larp/gradient.sh"
lvl=$(level_read "$state")
case "$lvl" in
  0) icon="🔓" text="OPSEC: VULNERABLE" ;;
  1) icon="🔒" text="OPSEC: GUARDED" ;;
  2) icon="🔐" text="OPSEC: HARDENED" ;;
  3) icon="🛡️" text="OPSEC: FORTIFIED" ;;
  4) icon="😈" text="OPSEC DEMON (MAX)" ;;
esac
# Dots light up to the level; the max (4) shows three rainbow stars instead, about a third of the colour
# wheel apart and cycling three times as fast as the label (one lap every 8 s).
dots=""
for (( i = 1; i <= 3; i++ )); do
  (( i > 1 )) && dots+=" "
  if (( lvl == 4 )); then dots+=$(RAINBOW_SPEED=45 paint "★" 2 4 "" $(( (i - 1) * 7 )))
  elif (( i <= lvl )); then dots+=$(paint "●" 2 "$lvl" "" $(( (i - 1) * 2 ))); else dots+=$'\e[90m●\e[0m'; fi
done
if (( lvl == 2 )); then
  dots=$(paint_pair "●" "255 105 0|255 75 0|255 50 0" "" 0)" "$(paint_pair "●" "255 105 0|255 75 0|255 50 0" "" 2)" "$'\e[90m●\e[0m'
  label=$(paint_pair "OPSEC:" "255 75 0|255 35 10" "" 6)" "$(paint "HARDENED" 2 2 "" 13)
else
  label=$(paint "$text" 2 "$lvl" "$( (( lvl == 4 )) && echo 1)" 6)
fi
printf '%s %s %s\n' "$icon" "$dots" "$label"
