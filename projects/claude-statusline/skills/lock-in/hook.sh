#!/usr/bin/env bash
# SessionStart hook for the lock-in segment ("hook.sh session"). Prints nothing.
# When the lock-in level (set with /larp) is 1-4, a new session (startup or /clear) starts its own
# timer from now in claude-toggles/lock-in.d/<session_id>; resume and compact keep it. Other running
# sessions are not touched. Timer files older than 7 days are pruned. Does nothing while /larp is off.
input="$(cat)"
toggles="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles"
state="$toggles/lock-in"
sessions="$toggles/lock-in.d"
[[ -e "$toggles/larp.off" ]] && exit 0
[[ $1 == session ]] || exit 0
sid="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)"
[[ $sid =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
source "$HOME/.claude/skills/larp/level.sh"
source_="$(printf '%s' "$input" | jq -r '.source // empty' 2>/dev/null)"
[[ -d $sessions ]] && find "$sessions" -maxdepth 1 -type f -mtime +7 -delete 2>/dev/null
if (( $(level_read "$state") > 0 )); then
  mkdir -p "$sessions"
  if [[ $source_ == startup || $source_ == clear || ! -s "$sessions/$sid" ]]; then
    date +%s > "$sessions/$sid"
  fi
fi
exit 0
