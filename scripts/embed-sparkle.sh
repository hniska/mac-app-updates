#!/usr/bin/env bash
# Copy Sparkle.framework into an app bundle and sign it, inside out.
#
# Why: the app bundle is built by hand (SwiftPM and shell), not by Xcode.
# Nothing embeds or signs the framework for us. The order is from the
# Sparkle docs (code signing without Xcode). Do not use --deep: the
# Downloader service has its own entitlements.
#
# Usage: embed-sparkle.sh APP --framework PATH --identity ID [--keep-xpc] [--no-timestamp]
#   APP             the .app bundle (it must exist)
#   --framework     path of Sparkle.framework (see sparkle-tools.sh --framework)
#   --identity      codesign identity, or "-" for ad-hoc (no timestamp and no
#                   hardened runtime then: library validation would refuse the
#                   ad-hoc framework. Sign the app the same way.)
#   --keep-xpc      keep the XPC services and sign them (sandboxed apps)
#   --no-timestamp  sign with no secure timestamp (offline builds)
#
# By default the XPC services are removed. A non-sandboxed app does not need them.
# This script does not sign the outer app. Sign it after this script.
set -euo pipefail

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "error: $*" >&2; exit 1; }

APP=""; FRAMEWORK=""; IDENTITY=""; KEEP_XPC=0; TIMESTAMP=1
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --framework) [ $# -ge 2 ] || { echo "error: --framework needs a value" >&2; exit 2; }; FRAMEWORK="$2"; shift 2 ;;
    --identity) [ $# -ge 2 ] || { echo "error: --identity needs a value" >&2; exit 2; }; IDENTITY="$2"; shift 2 ;;
    --keep-xpc) KEEP_XPC=1; shift ;;
    --no-timestamp) TIMESTAMP=0; shift ;;
    -*) echo "error: unknown option: $1" >&2; exit 2 ;;
    *) [ -z "$APP" ] || { echo "error: more than one APP" >&2; exit 2; }; APP="$1"; shift ;;
  esac
done
[ -n "$APP" ] || { echo "error: APP is missing. Run with --help." >&2; exit 2; }
[ -n "$FRAMEWORK" ] || { echo "error: --framework is missing." >&2; exit 2; }
[ -n "$IDENTITY" ] || { echo "error: --identity is missing. Use '-' for ad-hoc." >&2; exit 2; }

[ -d "$APP/Contents" ] || die "Not an app bundle: $APP"
[ -d "$FRAMEWORK/Versions" ] || die "Not a framework: $FRAMEWORK. Run sparkle-tools.sh --framework to find it."

# Build the codesign flags. An ad-hoc signature has no secure timestamp.
# An ad-hoc signature has no hardened runtime either. The hardened runtime turns on
# library validation: the app then refuses a framework with another Team ID, and an
# ad-hoc framework has none. The app would fail at launch. It has no value for an
# ad-hoc build, so it is used only with a real identity.
SIGN=(codesign --force --sign "$IDENTITY")
if [ "$IDENTITY" != "-" ]; then
  SIGN+=(--options runtime)
  if [ "$TIMESTAMP" -eq 1 ]; then SIGN+=(--timestamp); fi
fi

DEST="$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP/Contents/Frameworks"
rm -rf "$DEST"
ditto "$FRAMEWORK" "$DEST"

# The version folder comes from the Versions/Current link. It is not always "B".
[ -L "$DEST/Versions/Current" ] || die "Versions/Current is missing in $FRAMEWORK."
VERSION="$(readlink "$DEST/Versions/Current")"
V="$DEST/Versions/$VERSION"
[ -d "$V" ] || die "Versions/Current points to '$VERSION', but that folder is missing."

need() { [ -e "$1" ] || die "Expected item is missing: $1. This Sparkle version may have a new layout."; }
need "$V/Autoupdate"
need "$V/Updater.app"

if [ "$KEEP_XPC" -eq 1 ]; then
  need "$V/XPCServices/Installer.xpc"
  need "$V/XPCServices/Downloader.xpc"
  "${SIGN[@]}" "$V/XPCServices/Installer.xpc"
  "${SIGN[@]}" --preserve-metadata=entitlements "$V/XPCServices/Downloader.xpc"
else
  rm -rf "$V/XPCServices"
  rm -f "$DEST/XPCServices"
fi

"${SIGN[@]}" "$V/Autoupdate"
"${SIGN[@]}" "$V/Updater.app"
"${SIGN[@]}" "$DEST"

codesign --verify --strict "$DEST" || die "The signed framework does not verify."
echo "Sparkle embedded and signed: $DEST"
