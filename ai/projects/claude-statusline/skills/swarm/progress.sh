#!/usr/bin/env bash
# Status-line helper: prints the /swarm multiplier bar.
# Levels (larp/level.sh): 0 = 1x grey, 1 = 5x, 2 = 10x, 3 = 15x, 4 (secret max) = 20x MAX rainbow;
# colours from larp/gradient.sh (swarm's offset is 0).
state="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles/swarm"
source "$HOME/.claude/skills/larp/level.sh"
source "$HOME/.claude/skills/larp/gradient.sh"
lvl=$(level_read "$state")
case "$lvl" in
  0) text="Swarm ▌░░░░░░░░░   1x" ;;
  1) text="SWARM ██▌░░░░░░░   5x" ;;
  2) text="SWARM IT █████░░░░░  10x" ;;
  3) text="SWARM IT! ███████▌░░  15x" ;;
  4) text="SWARM IT!!! ██████████  MAX" ;;
esac
paint "$text" 0 "$lvl" "$( (( lvl == 4 )) && echo 1)"; printf '\n'
