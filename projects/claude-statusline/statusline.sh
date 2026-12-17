#!/usr/bin/env bash
# Claude Code status line: context window usage and the 5-hour and 7-day rate-limit windows,
# followed by the optional /larp segments when they are installed.
#   statusline.sh          -> status-line mode: prints one ANSI-coloured line
#   statusline.sh --hook   -> SessionStart hook mode: prints {"systemMessage": ...} JSON
# Claude Code only includes .rate_limits in the status-line input after the first API
# response, so the last values seen are cached and shown (dimmed, marked "~") until fresh
# data arrives.
input=$(cat)
mode=${1:-statusline}

cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/claude-statusline"
cache="$cache_dir/rate_limits.json"

live=$(jq -c '.rate_limits // empty' <<<"$input" 2>/dev/null)
stale=0
limits=
if [[ -n $live && $live != "{}" ]]; then
  mkdir -p "$cache_dir"
  jq -c --argjson t "$(date +%s)" '{saved_at: $t, rate_limits: .}' <<<"$live" >"$cache.tmp" && mv "$cache.tmp" "$cache"
  limits=$live
elif [[ -r $cache ]]; then
  limits=$(jq -c '.rate_limits // empty' "$cache" 2>/dev/null)
  stale=1
fi

# Percentage for a window; a cached window whose resets_at (epoch seconds) has passed reads as 0.
pct() {
  [[ -z $limits ]] && return
  jq -r --arg w "$1" --argjson now "$(date +%s)" --argjson stale "$stale" '
    .[$w] as $x
    | if $x == null or $x.used_percentage == null then empty
      elif $stale == 1 and ($x.resets_at | type) == "number" and $x.resets_at < $now then 0
      else $x.used_percentage end' <<<"$limits"
}

bar() {
  local v=$1 width=10 i
  if [[ -z $v ]]; then
    printf '\e[90m'; for ((i=0;i<width;i++)); do printf '░'; done; printf '\e[0m  --'
    return
  fi
  local p=${v%.*}; (( p > 100 )) && p=100
  local filled=$(( (p * width + 50) / 100 ))
  local color='\e[32m'; (( p > 50 )) && color='\e[33m'; (( p > 75 )) && color='\e[31m'
  (( stale )) && color="\e[2m$color"
  printf '%b' "$color"; for ((i=0;i<filled;i++)); do printf '█'; done
  printf '\e[0m\e[90m'; for ((i=filled;i<width;i++)); do printf '░'; done
  printf '\e[0m %3d%%' "$p"
  (( stale )) && printf '\e[90m~\e[0m'
}

plain() { [[ -n $1 ]] && printf '%d%%' "${1%.*}" || printf -- '--'; }

five=$(pct five_hour)
week=$(pct seven_day)

# Current session context: used percentage of the model's context window, plus tokens used.
ctx=$(jq -r '.context_window.used_percentage // empty' <<<"$input" 2>/dev/null)
ctx_tokens=$(jq -r '.context_window | select(. != null) | (.current_usage // {}) as $u
  | (($u.input_tokens // 0) + ($u.cache_creation_input_tokens // 0) + ($u.cache_read_input_tokens // 0)) as $t
  | (.context_window_size // 0) as $s
  | def k(n): if n >= 1000000 then "\(n/1000000*10|floor/10)M" elif n >= 1000 then "\(n/1000|floor)k" else "\(n)" end;
    if $s > 0 then "\(k($t))/\(k($s))" else empty end' <<<"$input" 2>/dev/null)

if [[ $mode == --hook ]]; then
  if [[ -z $limits ]]; then
    msg="Usage: no data cached yet (shown after the first response)"
  else
    saved=$(jq -r '.saved_at // 0' "$cache" 2>/dev/null || echo 0)
    age=$(( ($(date +%s) - saved) / 60 ))
    msg="Usage (last seen ${age}m ago): 5h $(plain "$five")  │  7d $(plain "$week")"
  fi
  jq -nc --arg m "$msg" '{systemMessage: $m}'
else
  ctx_bar=$(stale=0; bar "$ctx")
  [[ -n $ctx_tokens ]] && ctx_bar+=$(printf ' \e[90m%s\e[0m' "$ctx_tokens")
  # Optional /larp segments (swarm, no-mistakes, opsec, lock-in), skipped when /larp has hidden them.
  extras=""
  if [[ ! -e "${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles/larp.off" ]]; then
    for name in swarm no-mistakes opsec lock-in; do
      seg="$HOME/.claude/skills/$name/progress.sh"
      [[ -x $seg ]] || continue
      out=$("$seg" <<<"$input" 2>/dev/null)
      [[ -n $out ]] && extras+="  │  $out"
    done
  fi
  printf 'ctx %s  │  5h %s  │  7d %s%s\n' "$ctx_bar" "$(bar "$five")" "$(bar "$week")" "$extras"
fi