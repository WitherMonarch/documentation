#!/usr/bin/env bash
# Status-line helper: prints the /lock-in segment. Level 0: grey "geeked out" with a text-style fire
# (U+FE0E asks the terminal for the uncoloured glyph; terminals without one still draw the emoji).
# The level (larp/level.sh) sets the stage: 1 🔥 locking in…, 2 🔥🔥 LOCKED IN, 3 🔥🔥🔥 DEEP FOCUS,
# 4 (secret max) 🔥🔥🔥🔥 FLOW STATE, drawn in lock-in's colours from larp/gradient.sh (offset 3; max =
# rainbow), then this session's timer.
# The timer start is claude-toggles/lock-in.d/<session_id> (session_id from the status line JSON on
# stdin), created now if missing so each session has its own timer.
toggles="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles"
source "$HOME/.claude/skills/larp/level.sh"
source "$HOME/.claude/skills/larp/gradient.sh"
lvl=$(level_read "$toggles/lock-in")
if (( lvl == 0 )); then
  printf '\e[90m🔥\xef\xb8\x8e geeked out\e[0m\n'
  exit 0
fi
start=$(date +%s)
sid="$(jq -r '.session_id // empty' 2>/dev/null)"
if [[ $sid =~ ^[A-Za-z0-9_-]+$ ]]; then
  mine="$toggles/lock-in.d/$sid"
  if [[ ! -s "$mine" ]]; then
    mkdir -p "$toggles/lock-in.d"
    ( set -o noclobber; date +%s > "$mine" ) 2>/dev/null
  fi
  [[ -s "$mine" ]] && read -r start < "$mine"
fi
[[ $start =~ ^[0-9]+$ ]] || exit 0
t=$(( $(date +%s) - start )); (( t < 0 )) && t=0
case "$lvl" in
  1) icon="🔥"     text="locking in…" ;;
  2) icon="🔥🔥"   text="LOCKED IN" ;;
  3) icon="🔥🔥🔥" text="DEEP FOCUS" ;;
  4) icon="🔥🔥🔥🔥" text="FLOW STATE" ;;
esac
clock=$(printf '%02d:%02d:%02d' $(( t / 3600 )) $(( t % 3600 / 60 )) $(( t % 60 )))
# Level 2 swaps the emphasis: the label is the dimmer part and the timer the bright, bold one.
if (( lvl == 2 )); then
  printf '%s %s %s\n' "$icon" "$(paint "$text" 3 "$lvl" "" 0 75)" "$(paint "· $clock" 3 "$lvl" 1 $(( ${#text} + 1 )))"
else
  printf '%s %s %s\n' "$icon" "$(paint "$text" 3 "$lvl" 1 0)" "$(paint "· $clock" 3 "$lvl" "" $(( ${#text} + 1 )) 75)"
fi
