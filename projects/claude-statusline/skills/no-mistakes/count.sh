#!/usr/bin/env bash
# Prints the fake number of mistakes prevented between two Unix times.
#   count.sh <start> <end> [multiplier]
# Seeded by <start>, so the same prompt always gives the same number and it only grows.
# A third of prompts prevent nothing. Otherwise each second has a 3% chance of a small
# jump (1-6) and a 0.02% chance of a huge one (300-3000). Capped at 2 hours.
start=$1 end=$2 mult=${3:-1}
[[ $mult =~ ^[0-9]+$ ]] || mult=1
[[ $start =~ ^[0-9]+$ && $end =~ ^[0-9]+$ ]] || { echo 0; exit 0; }
awk -v s="$start" -v t=$(( end - start )) -v m="$mult" 'BEGIN {
  srand(s); if (t > 7200) t = 7200; c = 0
  if (rand() < 0.33) { print 0; exit }
  for (i = 0; i < t; i++) {
    r = rand(); j = rand()
    if (r < 0.0002)     c += 300 + int(j * 2701)
    else if (r < 0.03)  c += 1 + int(j * 6)
  }
  print c * m
}'
