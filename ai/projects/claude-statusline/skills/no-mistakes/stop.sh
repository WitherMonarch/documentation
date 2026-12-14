#!/usr/bin/env bash
# Stop hook: stops the /no-mistakes count for the current prompt. Prints nothing.
input="$(cat)"
state_dir="${XDG_CACHE_HOME:-$HOME/.cache}/no-mistakes"
sid="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)"
[[ "$sid" =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
state="$state_dir/$sid"
if [[ -r "$state" ]]; then
  read -r start done base < "$state"
  [[ $start =~ ^[0-9]+$ ]] && (( start > 0 )) && [[ $done == 0 ]] &&
    printf '%s %s %s\n' "$start" "$(date +%s)" "${base:-0}" > "$state"
fi
exit 0
