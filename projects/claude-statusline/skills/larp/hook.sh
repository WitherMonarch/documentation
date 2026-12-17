#!/usr/bin/env bash
# UserPromptSubmit hook for /larp, the one command for the joke status-line toggles
# (swarm, no-mistakes, opsec, lock-in). Never adds anything to the model's context;
# every /larp prompt is blocked (0 tokens).
#   /larp                   hide them when shown, show them when hidden
#   /larp on|enable         show them
#   /larp off|disable       hide them (status line segments and spinner lines)
#   /larp <0|1|2|3|MAX>     show them and set all four to that level (MAX must be upper case and is hidden: no
#                           message or hint names it)
# Off: creates claude-toggles/larp.off; the other hooks and the status line check it and do
# nothing. Levels are kept, so showing them again restores everything as it was.
input="$(cat)"
toggles="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles"
off="$toggles/larp.off"
skills="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
extras=(swarm no-mistakes opsec lock-in)
prompt="$(printf '%s' "$input" | jq -r '.prompt // empty' 2>/dev/null)"
shopt -s nocasematch
[[ "$prompt" =~ ^[[:space:]]*/larp([[:space:]]+(.*))?$ ]] || exit 0
arg="${BASH_REMATCH[2]}"; arg="${arg//[[:space:]]/}"
mkdir -p "$toggles"
if [[ -z $arg ]]; then [[ -e "$off" ]] && arg=on || arg=off; fi
shopt -u nocasematch
[[ $arg == MAX ]] || arg="${arg,,}"
case "$arg" in
  off|disable)
    : > "$off"
    "$skills/larp/spinner.sh"
    msg="larp: hidden" ;;
  on|enable)
    rm -f "$off"
    "$skills/larp/spinner.sh"
    msg="larp: shown" ;;
  0|1|2|3|MAX)
    rm -f "$off"
    source "$skills/larp/level.sh"
    for s in "${extras[@]}"; do level_apply "$toggles/$s" "$arg"; done
    (( LEVEL == 0 )) && rm -rf "$toggles/lock-in.d"
    "$skills/larp/spinner.sh"
    msg="larp: all four at level $LEVEL"
    (( LEVEL == 4 )) && msg="larp: everything MAX" ;;
  *) msg="larp: use 0, 1, 2 or 3 to set all four; on/off to show or hide; nothing to toggle" ;;
esac
jq -n --arg r "$msg" '{decision: "block", reason: $r}'
exit 0
