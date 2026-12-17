#!/usr/bin/env bash
# Status-line helper: prints the /no-mistakes segment.
# Level 0: grey "Making mistakes". Levels 1-4 (larp/level.sh) grow in intensity, in the level's
# colours from larp/gradient.sh (4, the secret max, = rainbow):
#   1 "Make no mistakes"      Typos corrected (x1)
#   2 "Make NO mistakes!"     Mistakes prevented! (x10)
#   3 "MAKE NO MISTAKES!!"    Catastrophes averted!! (x100)
#   4 "MAKE NO MISTAKES!!!"   LIVES SAVED!!! (x1000)
# The session's fake count grows while a prompt runs (bold) and holds still between prompts
# (regular weight, same text and colours).
# Level 2 splits the colours: dot and title in amber -> orange -> red-orange, the count in the level's
# palette, which ends in red.
input="$(cat)"
dir="$(dirname "$(readlink -f "$0")")"
source "$HOME/.claude/skills/larp/level.sh"
source "$HOME/.claude/skills/larp/gradient.sh"
lvl=$(level_read "${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles/no-mistakes")
if (( lvl == 0 )); then
  printf '\e[90m⬤ Making mistakes\e[0m\n'
  exit 0
fi
titles=("" "Make no mistakes" "Make NO mistakes!" "MAKE NO MISTAKES!!" "MAKE NO MISTAKES!!!")
units=("" "Typos corrected" "Mistakes prevented!" "Catastrophes averted!!" "LIVES SAVED!!!")
mults=(0 1 10 100 1000)
title="${titles[lvl]}" unit="${units[lvl]}"
# Wave positions: dot 0, title from 2, separator and count right after, so the pieces line up.
left="$(pair_for 1 "$lvl")"
(( lvl == 2 )) && left="255 185 0|255 125 0|255 75 0"
dot=$(paint_pair "⬤" "$left" "" 0)
k=$(( 3 + ${#title} ))
sid="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)"
state="${XDG_CACHE_HOME:-$HOME/.cache}/no-mistakes/$sid"
start=0 done=0 base=0
[[ "$sid" =~ ^[A-Za-z0-9_-]+$ && -r "$state" ]] && read -r start done base < "$state"
[[ $start =~ ^[0-9]+$ ]] || start=0
[[ $done =~ ^[0-9]+$ ]] || done=0
[[ $base =~ ^[0-9]+$ ]] || base=0
title=$(paint_pair "$title" "$left" 1 2)
if (( start == 0 )); then
  printf '%s %s %s\n' "$dot" "$title" "$(paint "· armed" 1 "$lvl" "" "$k")"
  exit 0
fi
running=0; end=$done
(( done == 0 )) && { running=1; end=$(date +%s); }
total=$(( base + $("$dir/count.sh" "$start" "$end" "${mults[lvl]}") ))
# Up to 99,999 in full; above that shortened and cut, not rounded: 100k, 1.2m, 100m, 1.5b.
if (( total < 100000 )); then
  fmt=$(printf '%s' "$total" | sed ':a;s/\B[0-9]\{3\}\>/,&/;ta')
elif (( total < 1000000 )); then
  fmt="$(( total / 1000 ))k"
else
  size=1000000 letter=m
  (( total >= 1000000000 )) && { size=1000000000; letter=b; }
  fmt="$(( total / size ))" tenth=$(( total % size * 10 / size ))
  (( fmt < 100 && tenth > 0 )) && fmt+=".$tenth"
  fmt+=$letter
fi
if (( running )); then
  tail=$(paint "· $fmt $unit" 1 "$lvl" 1 "$k")
else
  tail=$(paint "· $fmt $unit" 1 "$lvl" "" "$k")
fi
printf '%s %s %s\n' "$dot" "$title" "$tail"
