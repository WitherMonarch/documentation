# Sourced by the toggle skills' progress.sh scripts: one shared colour system for all four toggles.
#
# Each toggle has an offset (swarm 0, no-mistakes 1, opsec 2, lock-in 3) into two colour sequences:
#   LEVEL1: cool, blue -> blue-turquoise -> turquoise -> green
#   LEVEL2: warm, yellow (after the yellow-green "SWARM IT" in swarm/progress.sh) -> orange -> red -> red-purple
#   LEVEL3: purple, violet -> purple -> magenta -> hot pink
# Level 4 (the secret max) is the one shared rainbow; level 0 is grey. Everything moves left to right at the same speed.
LEVEL1=(
  "0 110 255|0 225 230"
  "70 140 255|0 225 195"
  "0 235 215|0 190 150"
  "0 205 95|90 240 140"
)
LEVEL2=(
  "235 225 30|255 200 0|255 150 0"
  "255 185 0|255 120 0|250 40 20"
  "255 85 0|250 30 35|215 20 115"
  "245 30 75|215 35 145|170 55 220"
)
WAVE_PERIOD=16     # seconds for a colour pair to travel one wave
WAVE_LENGTH=16     # characters per wave
RAINBOW_STEP=18    # hue degrees between neighbouring characters
RAINBOW_SPEED=15   # hue degrees per second (one lap every 24 s)

# wave_rgb PAIR START COUNT [dim%]
# Prints COUNT lines "r;g;b": the colours of character positions START.. at the current second.
# PAIR is "R G B|R G B" for a two-colour wave, or "R G B|R G B|R G B" to pass through a middle
# (bridge) colour; empty PAIR means the rainbow.
wave_rgb() {
  awk -v pair="$1" -v k0="$2" -v n="$3" -v dim="${4:-100}" -v t="$(date +%s)" \
      -v p="$WAVE_PERIOD" -v w="$WAVE_LENGTH" -v hs="$RAINBOW_STEP" -v hv="$RAINBOW_SPEED" 'BEGIN {
    if (pair != "") {
      m = split(pair, e, "|"); split(e[1], A, " ")
      if (m >= 3) { split(e[2], M, " "); split(e[3], Z, " ") } else { split(e[2], Z, " "); for (j = 1; j <= 3; j++) M[j] = (A[j] + Z[j]) / 2 }
    }
    for (k = k0; k < k0 + n; k++) {
      if (pair == "") {
        h = (k * hs - (t % 360) * hv) % 360; if (h < 0) h += 360
        x = int((h % 60) * 255 / 60); s = int(h / 60)
        if (s == 0) { r = 255; g = x; b = 0 } else if (s == 1) { r = 255 - x; g = 255; b = 0 }
        else if (s == 2) { r = 0; g = 255; b = x } else if (s == 3) { r = 0; g = 255 - x; b = 255 }
        else if (s == 4) { r = x; g = 0; b = 255 } else { r = 255; g = 0; b = 255 - x }
      } else {
        f = (1 - cos(2 * 3.14159265 * ((t % p) / p - k / w))) / 2
        if (f < 0.5) { u = f * 2; r = A[1] + (M[1] - A[1]) * u; g = A[2] + (M[2] - A[2]) * u; b = A[3] + (M[3] - A[3]) * u }
        else { u = (f - 0.5) * 2; r = M[1] + (Z[1] - M[1]) * u; g = M[2] + (Z[2] - M[2]) * u; b = M[3] + (Z[3] - M[3]) * u }
      }
      printf "%d;%d;%d\n", r * dim / 100, g * dim / 100, b * dim / 100
    }
  }'
}

# pair_for OFFSET LEVEL: the colour pair for levels 1-3, empty for the rainbow (4, max).
LEVEL3=(
  "80 70 255|160 60 255|235 120 255"
  "165 60 255|205 90 245"
  "210 40 220|245 70 200"
  "255 50 170|255 100 150"
)
pair_for() {
  case "$2" in
    1) printf '%s' "${LEVEL1[$1]}" ;;
    2) printf '%s' "${LEVEL2[$1]}" ;;
    3) printf '%s' "${LEVEL3[$1]}" ;;
  esac
}

# paint TEXT OFFSET LEVEL [bold] [start] [dim%]
# Draws TEXT in a toggle's colours for LEVEL (0 grey, 1-3 palette wave, 4 rainbow). START is the wave
# position of the first character, so pieces of one segment line up; DIM% scales brightness.
# Works per character (not per byte), so multibyte text such as █, ● or … is safe.
paint() {
  if (( $3 <= 0 )); then printf '\e[90m%s\e[0m' "$1"; return; fi
  paint_pair "$1" "$(pair_for "$2" "$3")" "$4" "$5" "$6"
}

# paint_pair TEXT PAIR [bold] [start] [dim%]
# Like paint, with an explicit colour pair ("R G B|R G B" or with a middle stop; empty = rainbow,
# which is always bold).
paint_pair() {
  local LC_ALL=C.UTF-8
  local s="$1" pair="$2" b="" k0=${4:-0} dim=${5:-100} out="" i n
  local -a rgb
  [[ -n $3 || -z $pair ]] && b="1;"
  n=${#s}
  mapfile -t rgb < <(wave_rgb "$pair" "$k0" "$n" "$dim")
  for (( i = 0; i < n; i++ )); do out+=$'\e['"${b}38;2;${rgb[i]}m${s:i:1}"; done
  printf '%s\e[0m' "$out"
}
