#!/usr/bin/env bash
# Print where the Sparkle tools (or the framework) are.
#
# Why: the other scripts need sign_update, generate_appcast and the framework.
# SwiftPM puts them under .build/artifacts after "swift package resolve".
#
# Usage: sparkle-tools.sh [--build-dir DIR] [--framework]
#   Default: print the absolute folder that holds sign_update.
#   --framework: print the absolute path of Sparkle.framework (macOS slice).
#   --build-dir: SwiftPM build folder. Default: .build
# Order: $SPARKLE_BIN, then DIR/artifacts/sparkle/Sparkle/bin, then a search in DIR.
set -euo pipefail

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; }
BUILD_DIR=".build"
WANT_FRAMEWORK=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --build-dir) [ $# -ge 2 ] || { echo "error: --build-dir needs a value" >&2; exit 2; }; BUILD_DIR="$2"; shift 2 ;;
    --framework) WANT_FRAMEWORK=1; shift ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

abs() { (cd "$1" && pwd); }
fail() {
  echo "error: $1" >&2
  echo "Run 'swift package resolve' in the package folder, or set SPARKLE_BIN to the folder that holds sign_update." >&2
  exit 1
}

# Find the bin folder.
BIN=""
if [ -n "${SPARKLE_BIN:-}" ]; then
  [ -x "$SPARKLE_BIN/sign_update" ] || fail "SPARKLE_BIN has no sign_update: $SPARKLE_BIN"
  BIN="$(abs "$SPARKLE_BIN")"
elif [ -x "$BUILD_DIR/artifacts/sparkle/Sparkle/bin/sign_update" ]; then
  BIN="$(abs "$BUILD_DIR/artifacts/sparkle/Sparkle/bin")"
elif [ -d "$BUILD_DIR" ]; then
  FOUND="$(find "$BUILD_DIR" -path '*artifacts*' -type f -name sign_update 2>/dev/null | head -n 1 || true)"
  if [ -n "$FOUND" ]; then BIN="$(abs "$(dirname "$FOUND")")"; fi
fi
[ -n "$BIN" ] || fail "Could not find sign_update under $BUILD_DIR."

if [ "$WANT_FRAMEWORK" -eq 0 ]; then
  echo "$BIN"
  exit 0
fi

# The framework sits next to bin: <Sparkle>/Sparkle.xcframework/macos-*/Sparkle.framework
ROOT="$(dirname "$BIN")"
FW=""
for cand in "$ROOT"/Sparkle.xcframework/macos-*/Sparkle.framework; do
  if [ -d "$cand" ]; then FW="$cand"; break; fi
done
[ -n "$FW" ] || fail "Could not find Sparkle.framework next to $BIN."
echo "$(abs "$FW")"
