#!/usr/bin/env bash
# Installs the status line and the /larp extras into ~/.claude and adds their entries to
# ~/.claude/settings.json. Every file it replaces is backed up first (*.bak-<timestamp>).
#   ./install.sh               install or update
#   ./install.sh --uninstall   remove the files and settings entries this script adds
set -euo pipefail

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
claude="$HOME/.claude"
settings="$claude/settings.json"
stamp="$(date +%Y%m%d-%H%M%S)"
status_cmd='~/.claude/statusline.sh'
hooks='[
  ["SessionStart",     "~/.claude/statusline.sh --hook"],
  ["SessionStart",     "~/.claude/skills/lock-in/hook.sh session"],
  ["UserPromptSubmit", "~/.claude/skills/no-mistakes/hook.sh"],
  ["UserPromptSubmit", "~/.claude/skills/larp/hook.sh"],
  ["Stop",             "~/.claude/skills/no-mistakes/stop.sh"],
  ["SessionEnd",       "~/.claude/skills/no-mistakes/end.sh"]
]'

die() { echo "install.sh: $*" >&2; exit 1; }
(( BASH_VERSINFO[0] >= 4 )) || die "bash 4 or newer is required"
for cmd in jq awk; do command -v "$cmd" >/dev/null || die "$cmd is required"; done

# Files to install, relative to this directory: statusline.sh and everything under skills/.
mapfile -t files < <(cd "$src" && { echo statusline.sh; find skills -type f; } | sort)

backup() { [[ -e $1 ]] && cp -p "$1" "$1.bak-$stamp" && echo "backed up $1 -> $1.bak-$stamp"; return 0; }

# update_settings FILTER [jq args...]: applies a jq filter to settings.json, validates, then replaces the file in one step
# (a running session never sees a half-written file), keeping its permissions.
update_settings() {
  local filter=$1 tmp target; shift
  target="$(readlink -f "$settings")"
  tmp="$(mktemp "$target.XXXXXX")"
  if jq --argjson h "$hooks" --arg s "$status_cmd" "$@" "$filter" "$settings" > "$tmp" && jq -e . "$tmp" >/dev/null; then
    chmod --reference="$target" "$tmp"; mv -f "$tmp" "$target"
  else
    rm -f "$tmp"; die "could not update $settings (left unchanged)"
  fi
}

install_all() {
  mkdir -p "$claude"
  [[ -f $settings ]] || echo '{}' > "$settings"
  jq -e . "$settings" >/dev/null || die "$settings is not valid JSON; fix it first"

  for f in "${files[@]}"; do
    dest="$claude/$f"
    if [[ -e $dest ]] && ! cmp -s "$src/$f" "$dest"; then backup "$dest"; fi
    mode=644; [[ $(head -c2 "$src/$f") == '#!' ]] && mode=755
    install -D -m "$mode" "$src/$f" "$dest"
  done
  echo "installed ${#files[@]} files into $claude"

  old="$(jq -r '.statusLine.command // empty' "$settings")"
  [[ -n $old && $old != "$status_cmd" ]] && echo "note: replacing your statusLine command ($old)"
  backup "$settings"
  update_settings '
    .statusLine = {type: "command", command: $s, refreshInterval: 1}
    | reduce $h[] as [$e, $c] (.;
        if any(.hooks[$e][]?.hooks[]?.command; . == $c) then .
        else .hooks[$e] += [{hooks: [{type: "command", command: $c}]}] end)'
  echo "updated $settings (statusLine and hooks)"
  echo "done: start a new Claude Code session, then try /larp 1"
}

uninstall_all() {
  if [[ -f $settings ]]; then
    backup "$settings"
    local lines taglines
    lines="$(sed 's/^[0-9] //' "$src/skills/lock-in/lines.txt" | jq -R . | jq -s 'map(select(test("\\S")))')"
    taglines="$(jq -R . "$src/skills/opsec/taglines.txt" | jq -s 'map(select(test("\\S")))')"
    update_settings '
      (if .statusLine.command == $s then del(.statusLine) else . end)
      | reduce $h[] as [$e, $c] (.;
          if .hooks[$e] then
            .hooks[$e] |= (map(.hooks |= map(select(.command != $c))) | map(select(.hooks | length > 0)))
          else . end)
      | if .hooks then .hooks |= with_entries(select(.value | length > 0)) else . end
      | if .hooks == {} then del(.hooks) else . end
      | if .spinnerVerbs and (.spinnerVerbs.verbs - $l == [] or .spinnerVerbs.verbs == $t)
        then del(.spinnerVerbs) else . end' --argjson l "$lines" --argjson t "$taglines"
    echo "removed the statusLine, hooks and spinnerVerbs entries from $settings"
  fi
  for f in "${files[@]}"; do rm -f "$claude/$f"; done
  # Claude Code writes editor types into a loaded mod's folder.
  rm -rf "$claude/skills/larp-rainbow/.claude-plugin/types"; rm -f "$claude/skills/larp-rainbow/tsconfig.json"
  for d in larp-rainbow/.claude-plugin larp-rainbow/hooks larp-rainbow larp swarm no-mistakes opsec lock-in; do
    rmdir "$claude/skills/$d" 2>/dev/null || true
  done
  echo "removed the installed files (backups *.bak-* were kept)"
  echo "state left in place: ${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles,"
  echo "  ${XDG_CACHE_HOME:-$HOME/.cache}/no-mistakes and ${XDG_CACHE_HOME:-$HOME/.cache}/claude-statusline"
}

case "${1:-}" in
  "") install_all ;;
  --uninstall) uninstall_all ;;
  *) die "usage: install.sh [--uninstall]" ;;
esac
