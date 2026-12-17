#!/usr/bin/env bash
# UserPromptSubmit hook for the no-mistakes segment. Never adds anything to the model's context.
# On every prompt, if the no-mistakes level (set with /larp) is 1-4, starts counting
# "mistakes prevented" for that prompt.
# The level is global and persists across sessions: claude-toggles/no-mistakes (larp/level.sh).
# Intensity: level 1 counts typos (x1), 2 mistakes (x10), 3 catastrophes (x100), max lives saved (x1000). The count is per session: state file "<start> <done> <total of earlier prompts>" (start 0 = nothing counted yet).
input="$(cat)"
dir="$(dirname "$(readlink -f "$0")")"
toggles="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles"
mode="$toggles/no-mistakes"
[[ -e "$toggles/larp.off" ]] && exit 0
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/no-mistakes"
sid="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)"
[[ "$sid" =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
state="$cache_dir/$sid"
prompt="$(printf '%s' "$input" | jq -r '.prompt // empty' 2>/dev/null)"
mkdir -p "$cache_dir" "$toggles"
source "$HOME/.claude/skills/larp/level.sh"
# /larp prompts are blocked and never run, so they must not start a count.
[[ "$prompt" =~ ^[[:space:]]*/larp([[:space:]]|$) ]] && exit 0
lvl=$(level_read "$mode")
(( lvl > 0 )) || exit 0
mults=(0 1 10 100 1000)
now=$(date +%s) start=0 done=0 base=0
[[ -r "$state" ]] && read -r start done base < "$state"
[[ $start =~ ^[0-9]+$ ]] || start=0
[[ $done =~ ^[0-9]+$ ]] || done=0
[[ $base =~ ^[0-9]+$ ]] || base=0
if (( start > 0 )); then
  (( done > 0 )) || done=$now
  base=$(( base + $("$dir/count.sh" "$start" "$done" "${mults[lvl]}") ))
fi
printf '%s 0 %s\n' "$now" "$base" > "$state"
exit 0
