#!/usr/bin/env bash
# Status-line helper: prints the /swarm multiplier bar.
# Levels (larp/level.sh): 0 = 1x grey, 1 = 5x, 2 = 10x, 3 = 15x, 4 (secret max) = 20x MAX rainbow;
# colours from larp/gradient.sh (swarm's offset is 0). The bar is full at 15x (9 cells, 3 per 5x); 20x runs
# 3 cells past a white end mark.
# Level 2 splits the colours: "SWARM IT" in yellow-greens, following on from the green where level 1 ends, then the
# bar and multiplier in the level's yellow -> amber palette.
state="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles/swarm"
source "$HOME/.claude/skills/larp/level.sh"
source "$HOME/.claude/skills/larp/gradient.sh"
lvl=$(level_read "$state")
case "$lvl" in
  0) text="Swarm ▌░░░░░░░░   1x" ;;
  1) text="SWARM ███░░░░░░   5x" ;;
  2) text="SWARM IT" bar="██████░░░  10x" ;;
  3) text="SWARM IT! █████████  15x" ;;
  4) text="SWARM IT!!! █████████" over="███  MAX" ;;
esac
if (( lvl == 2 )); then
  printf '%s %s\n' "$(paint_pair "$text" "140 238 95|215 232 40" "" 0)" "$(paint "$bar" 0 2 "" $(( ${#text} + 1 )))"
elif (( lvl == 4 )); then
  printf '%s\e[1;97m┃\e[0m%s\n' "$(paint "$text" 0 4 1)" "$(paint "$over" 0 4 1 $(( ${#text} + 1 )))"
else
  paint "$text" 0 "$lvl"; printf '\n'
fi
