#!/bin/bash
# Builds the spoon command-line tool into OUT/spoon and signs it.
#
#   scripts/build.sh [--sign IDENTITY] [--out DIR]
#
#   --sign  codesign identity, such as "Developer ID Application" (default: "-", ad hoc).
#           A real identity also turns on the hardened runtime and a secure timestamp, which
#           notarization requires.
#   --out   output folder (default: build)
#
# Needs a Mac with Apple silicon, macOS 15 or later, Clang 16 or later, and the Blood version
# pinned as `toolchain` in package.blood on PATH. Run `blood pkg fetch` first on a fresh checkout.
set -euo pipefail

SIGN="-"
OUT="build"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sign) SIGN="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

cd "$(dirname "$0")/.."
mkdir -p "$OUT"

blood build spoon.main -o "$OUT/spoon"

SIGN_FLAGS=(--force --identifier com.cmorrell.spoon --sign "$SIGN")
if [[ "$SIGN" != "-" ]]; then
  SIGN_FLAGS+=(--options runtime --timestamp)
fi
codesign "${SIGN_FLAGS[@]}" "$OUT/spoon"
codesign --verify --strict "$OUT/spoon"
"$OUT/spoon" --version
