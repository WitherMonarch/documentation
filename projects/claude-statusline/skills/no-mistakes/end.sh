#!/usr/bin/env bash
# SessionEnd hook: removes this session's /no-mistakes progress state. The global on/off
# setting is kept. Prints nothing.
input="$(cat)"
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/no-mistakes"
sid="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)"
[[ "$sid" =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
rm -f "$cache_dir/$sid" "$cache_dir/$sid.on"
exit 0
