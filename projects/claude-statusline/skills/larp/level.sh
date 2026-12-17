# Sourced by the toggle hooks and progress scripts: shared level handling.
# Levels 0-3 are the public ones; 4 is the secret max. State file: "<level> <remembered level>"
# (level 0 = off; remembered is 1-4).

# level_read FILE: prints the current level (0 when missing or invalid).
level_read() {
  local l=0 r
  [[ -r $1 ]] && read -r l r < "$1"
  [[ $l =~ ^[0-4]$ ]] || l=0
  printf '%s' "$l"
}

# level_apply FILE ARG: applies a command argument and writes the file.
#   nothing: next public level (0 -> 1 -> 2 -> 3 -> 0; from max back to 0)
#   0|off|disable: 0, remembering the level   1|2|3: that level   max: the secret max (4 is not accepted)
#   on|enable: the remembered level (1 if none)
# Sets LEVEL (new) and PREV (old). Returns 1 for an unknown argument and writes nothing.
level_apply() {
  local l=0 r=1 a="${2,,}"
  [[ -r $1 ]] && read -r l r < "$1"
  [[ $l =~ ^[0-4]$ ]] || l=0
  [[ $r =~ ^[1-4]$ ]] || r=1
  PREV=$l
  case "$a" in
    "") (( l >= 3 )) && LEVEL=0 || LEVEL=$(( l + 1 )) ;;
    0|off|disable) LEVEL=0 ;;
    1|2|3) LEVEL=$a ;;
    max) LEVEL=4 ;;
    on|enable) LEVEL=$r ;;
    *) return 1 ;;
  esac
  (( LEVEL > 0 )) && r=$LEVEL
  mkdir -p "$(dirname "$1")"
  printf '%s %s\n' "$LEVEL" "$r" > "$1"
}
