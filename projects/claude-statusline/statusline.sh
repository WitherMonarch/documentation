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

# rainbow_seg LABEL PCT START [NUMBERS]: like "LABEL bar", with the label, filled cells, percentage and
# numbers in the bold moving rainbow from larp/gradient.sh; empty cells stay grey. START is the wave position.
rainbow_seg() {
  local label=$1 v=$2 k=$3 numbers=$4 width=10 dim=100 p filled full empty
  if [[ -z $v ]]; then paint "$label" 0 4 "" "$k"; printf ' \e[90m%s\e[0m\e[1m  --\e[0m' "░░░░░░░░░░"; return; fi
  p=${v%.*}; (( p > 100 )) && p=100
  filled=$(( (p * width + 50) / 100 ))
  (( stale )) && dim=60
  printf -v full '%*s' "$filled" ''; printf -v empty '%*s' "$(( width - filled ))" ''
  paint "$label ${full// /█}" 0 4 "" "$k" "$dim"
  printf '\e[90m%s\e[0m' "${empty// /░}"
  paint "$(printf ' %3d%%' "$p")${numbers:+ $numbers}" 0 4 "" $(( k + ${#label} + 1 + width )) "$dim"
  (( stale )) && printf '\e[1;90m~\e[0m'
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
  toggles="${XDG_STATE_HOME:-$HOME/.local/state}/claude-toggles"
  larp="$HOME/.claude/skills/larp"
  level=0
  [[ ! -e $toggles/larp.off && -r $toggles/swarm && -r $larp/gradient.sh ]] && read -r level _ < "$toggles/swarm"
  if [[ $level == 4 ]]; then
    source "$larp/gradient.sh"
    ctx_seg=$(stale=0; rainbow_seg CTX "$ctx" 0 "$ctx_tokens")
    five_seg=$(rainbow_seg 5h "$five" 34)
    week_seg=$(rainbow_seg 7d "$week" 57)
    # These dividers take the colour three characters before the segment they lead into.
    div_five=$(paint "│" 0 4 "" 31); div_week=$(paint "│" 0 4 "" 54)
  else
    ctx_seg="ctx $(stale=0; bar "$ctx")"
    [[ -n $ctx_tokens ]] && ctx_seg+=$(printf ' \e[90m%s\e[0m' "$ctx_tokens")
    five_seg="5h $(bar "$five")"
    week_seg="7d $(bar "$week")"
    div_five="│" div_week="│"
  fi
  # Optional /larp segments (swarm, no-mistakes, opsec, lock-in), skipped when /larp has hidden them.
  extras="" div="│" n=0
  if [[ ! -e $toggles/larp.off ]]; then
    for name in swarm no-mistakes opsec lock-in; do
      seg="$HOME/.claude/skills/$name/progress.sh"
      [[ -x $seg ]] || continue
      out=$("$seg" <<<"$input" 2>/dev/null)
      [[ -n $out ]] || continue
      # A quarter of the rainbow between one divider and the next.
      [[ $level == 4 ]] && div=$(paint "│" 0 4 "" $(( n * 5 - 3 )))
      n=$(( n + 1 ))
      extras+="  $div  $out"
    done
  fi
  printf '%s  %s  %s  %s  %s%s\n' "$ctx_seg" "$div_five" "$five_seg" "$div_week" "$week_seg" "$extras"
fi