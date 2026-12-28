#!/usr/bin/env bash
# Builds Spoon.app: compiles the Blood app (`spoon.gui.main`), wraps it in a bundle with
# mac/Info.plist and an icon made from mac/Spoon.png, and signs it.
#
# Usage: scripts/build-app.sh [--version X.Y.Z] [--sign IDENTITY] [--out DIR]
#
#   --version   CFBundleShortVersionString and CFBundleVersion (default: version in package.blood)
#   --sign      codesign identity, such as "Developer ID Application" (default: "-", ad hoc).
#               A real identity also turns on the hardened runtime and a secure timestamp,
#               which notarization requires.
#   --out       output directory (default: build)
#
# Needs a Mac with Apple silicon, the Blood version pinned as `toolchain` in package.blood on
# PATH, and Xcode's command line tools. Run `blood pkg fetch` first on a fresh checkout.
set -euo pipefail

APP_NAME="Spoon"
VERSION=""
SIGN_ID="-"
OUT="build"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --sign) SIGN_ID="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "build-app.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
if [[ -z "$VERSION" ]]; then
  VERSION=$(sed -nE 's/^[[:space:]]*version:[[:space:]]*"([^"]+)".*/\1/p' "$ROOT/package.blood")
fi
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd -P)"
APP="$OUT/$APP_NAME.app"

echo "Compiling $APP_NAME $VERSION"
(cd "$ROOT" && MACOSX_DEPLOYMENT_TARGET=15.0 blood build spoon.gui.main -o "$OUT/spoon-app")

echo "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$OUT/spoon-app" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/mac/Info.plist" "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"

# The icon: every size iconutil wants, from the one 1024-point PNG.
ICONSET="$OUT/$APP_NAME.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ROOT/mac/Spoon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$ROOT/mac/Spoon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/$APP_NAME.icns"
rm -rf "$ICONSET"

echo "Signing with identity: $SIGN_ID"
SIGN_FLAGS=(--force --identifier com.cmorrell.spoon --sign "$SIGN_ID")
if [[ "$SIGN_ID" != "-" ]]; then
  SIGN_FLAGS+=(--options runtime --timestamp)
fi
# Inside-out, never --deep: the executable first, then the bundle.
codesign "${SIGN_FLAGS[@]}" "$APP/Contents/MacOS/$APP_NAME"
codesign "${SIGN_FLAGS[@]}" "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP ($VERSION)"
