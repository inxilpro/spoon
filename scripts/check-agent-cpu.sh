#!/bin/sh
# Fails if a spoon-agent binary uses instructions that old x86-64 CPUs lack (AVX, BMI,
# POPCNT, LZCNT, SSE4), such as the Core 2 and Sandy Bridge chips in older Intel Mac minis.
# Blood builds for x86-64-v3 unless BLOOD_CPU=generic is set.
set -eu
bin=${1:?usage: check-agent-cpu.sh BINARY}
found=$(objdump -d --no-show-raw-insn "$bin" \
  | awk -F'\t' 'NF >= 2 { split($2, w, " "); print w[1] }' \
  | grep -E '^(v[a-z0-9]+|andn|bextr|blsi|blsmsk|blsr|bzhi|shlx|shrx|sarx|rorx|pdep|pext|mulx|popcnt|lzcnt|movbe|crc32|ptest|pblendw|pblendvb|pmulld|pminud|pmaxud|pinsrd|pinsrq|pextrd|pextrq|roundsd|roundss|pcmpestri|pcmpistri)$' \
  | sort | uniq -c | sort -rn || true)
if [ -n "$found" ]; then
  echo "$bin uses instructions older x86-64 CPUs do not have; build it with BLOOD_CPU=generic:" >&2
  echo "$found" | head -20 >&2
  exit 1
fi
echo "$bin runs on any x86-64 CPU"
