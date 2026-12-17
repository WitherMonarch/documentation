#!/usr/bin/env bash
# Sets spinnerVerbs in settings.json from the joke toggles that are on:
#   opsec max (level 4) -> opsec/taglines.txt only (supersedes lock-in)
#   otherwise lock-in level 1-4 -> the lines for that level in lock-in/lines.txt ("<level> <text>" per
#   line; level 4 uses the level 3 lines)
# Nothing on, or /larp off -> spinnerVerbs = append with no verbs (built-in spinner only).
# The key is set rather than deleted because a running session keeps the old verbs when
# the key disappears, but picks up a changed value.
# Builds the new settings in a temp file and checks it parses, then writes it into settings.json
# in place (same inode), and writes it once more 1 s later in a detached background job, so a
# running session that misses the change made while the hook runs still sees a second one
# (unless a newer run has started by then).
settings="${OPSEC_SETTINGS:-$HOME/.claude/settings.json}"
skills="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
toggles="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles"
[[ -f "$settings" ]] || exit 0
verbs=""
if [[ ! -e "$toggles/larp.off" ]]; then
  lvl=0; [[ -r "$toggles/opsec" ]] && read -r lvl _ < "$toggles/opsec"
  if [[ $lvl == 4 ]]; then
    verbs="$(cat "$skills/opsec/taglines.txt")"
  elif li=0 && read -r li _ 2>/dev/null < "$toggles/lock-in" && [[ $li =~ ^[1-4]$ ]]; then
    (( li == 4 )) && li=3
    verbs="$(sed -n "s/^$li //p" "$skills/lock-in/lines.txt")"
  fi
fi
if [[ -n $verbs ]]; then
  verbs="$(printf '%s\n' "$verbs" | grep -v '^[[:space:]]*$' | jq -R . | jq -s .)"
  filter='.spinnerVerbs = {mode: "replace", verbs: $v}'
else
  verbs='[]' filter='.spinnerVerbs = {mode: "append", verbs: $v}'
fi
tmp="$(mktemp "$settings.toggles.XXXXXX")"
# Each run takes a new generation number; the delayed second write only happens if no newer run
# has started since, so a quick /opsec then /lock-in cannot have the older run's verbs win.
gen_file="$toggles/.spinner-gen"
mkdir -p "$toggles"
gen="$(date +%s%N)"
printf '%s\n' "$gen" > "$gen_file"
if jq --argjson v "$verbs" "$filter" "$settings" > "$tmp" && jq -e . "$tmp" >/dev/null; then
  cat "$tmp" > "$settings"
  ( sleep 1
    cur=""; read -r cur < "$gen_file" 2>/dev/null
    [[ $cur == "$gen" && -f "$tmp" ]] && cat "$tmp" > "$settings"
    rm -f "$tmp" ) </dev/null >/dev/null 2>&1 &
  disown
else
  rm -f "$tmp"
fi
