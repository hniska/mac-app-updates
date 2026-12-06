#!/usr/bin/env bash
# Make a signed appcast.xml for one release zip. Local only.
#
# Why: the feed is the switch that users see. This script checks the zip, the
# key and the build number first, so a wrong release cannot reach users.
# It writes only to DIR. It uploads nothing.
#
# Usage: make-appcast.sh --zip FILE --out DIR
#                        (--download-url-prefix URL | --download-url URL)
#                        (--account NAME | --ed-key-file FILE)
#                        [--feed-url URL] [--build-dir DIR] [--keep N]
#        make-appcast.sh --zip FILE --print-archive-name
#        make-appcast.sh --zip FILE --check-only (--account NAME | --ed-key-file FILE)
#                        [--feed-url URL] [--build-dir DIR]
#   --zip                 zip of the signed app (one .app inside)
#   --out                 folder for the archives and appcast.xml
#   --download-url-prefix URL folder where the zips will be served.
#                         The zip URL is URL/<name>-<build>.zip
#   --download-url URL    the full address of the zip, for a host with no plain
#                         file names (for example a link with ?key=...&dl=1).
#                         Give this or --download-url-prefix, not both.
#                         The folder must hold no other zip.
#   --account             name of the signing key in the login Keychain
#   --ed-key-file         file with the private key (base64 of a 32-byte seed)
#   --feed-url            the live feed. Refuse when the build number is not higher.
#                         A 404 means first release.
#   --build-dir           SwiftPM build folder (default .build)
#   --keep N              keep N items in the feed. Default: keep all.
#                         Older zips move to DIR/old_updates/. Do not upload them.
#   --print-archive-name  print the archive name (<CFBundleName>-<build>.zip)
#                         and stop. Needs only --zip.
#   --check-only          run the checks that come before any file is written
#                         (app, key, feed build number) and stop. Writes nothing.
#
# The feed must have an EdDSA signature. generate_appcast adds it when the app
# has SURequireSignedFeed in its Info.plist. The script fails when it is missing.
set -euo pipefail

usage() { sed -n '2,36p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "error: $*" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/lib/url-rules.sh"

ZIP=""; OUT=""; PREFIX=""; DLURL=""; PRINT_NAME=0; CHECK_ONLY=0; ACCOUNT=""; KEYFILE=""; FEED=""; BUILD_DIR=".build"; KEEP=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --print-archive-name) PRINT_NAME=1; shift ;;
    --check-only) CHECK_ONLY=1; shift ;;
    --zip|--out|--download-url-prefix|--download-url|--account|--ed-key-file|--feed-url|--build-dir|--keep)
      [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
      case "$1" in
        --zip) ZIP="$2" ;; --out) OUT="$2" ;; --download-url-prefix) PREFIX="$2" ;; --download-url) DLURL="$2" ;;
        --account) ACCOUNT="$2" ;; --ed-key-file) KEYFILE="$2" ;; --feed-url) FEED="$2" ;;
        --build-dir) BUILD_DIR="$2" ;; --keep) KEEP="$2" ;;
      esac
      shift 2 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$ZIP" ] || { echo "error: --zip is missing." >&2; exit 2; }
if [ "$PRINT_NAME" -eq 0 ]; then
  if [ "$CHECK_ONLY" -eq 0 ]; then
    [ -n "$OUT" ] || { echo "error: --out is missing." >&2; exit 2; }
    if [ -n "$PREFIX" ] && [ -n "$DLURL" ]; then echo "error: use --download-url-prefix or --download-url, not both." >&2; exit 2; fi
    if [ -z "$PREFIX" ] && [ -z "$DLURL" ]; then echo "error: give --download-url-prefix or --download-url." >&2; exit 2; fi
  fi
  if [ -n "$ACCOUNT" ] && [ -n "$KEYFILE" ]; then echo "error: use --account or --ed-key-file, not both." >&2; exit 2; fi
  if [ -z "$ACCOUNT" ] && [ -z "$KEYFILE" ]; then echo "error: give --account or --ed-key-file." >&2; exit 2; fi
fi
if [ -n "$PREFIX" ]; then
  PROBLEM="$(url_problem "$PREFIX")"
  [ -z "$PROBLEM" ] || die "--download-url-prefix is not allowed: $PROBLEM."
fi
if [ -n "$DLURL" ]; then
  PROBLEM="$(url_problem "$DLURL")"
  [ -z "$PROBLEM" ] || die "--download-url is not allowed: $PROBLEM."
fi
if [ -n "$KEEP" ]; then
  case "$KEEP" in ''|*[!0-9]*) die "--keep must be a whole number." ;; esac
  [ "$KEEP" -ge 1 ] || die "--keep must be 1 or more."
fi
[ -f "$ZIP" ] || die "Zip not found: $ZIP"
[ -z "$KEYFILE" ] || [ -f "$KEYFILE" ] || die "Key file not found: $KEYFILE"

BIN=""
if [ "$PRINT_NAME" -eq 0 ]; then BIN="$("$HERE/sparkle-tools.sh" --build-dir "$BUILD_DIR")"; fi
PB=/usr/libexec/PlistBuddy

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Read the app in the zip.
ditto -x -k "$ZIP" "$WORK/app"
APPS=()
while IFS= read -r line; do APPS+=("$line"); done < <(find "$WORK/app" -maxdepth 2 -name '*.app' -type d)
[ "${#APPS[@]}" -eq 1 ] || die "The zip must hold exactly one .app. Found ${#APPS[@]}."
INFO="${APPS[0]}/Contents/Info.plist"
[ -f "$INFO" ] || die "The app in the zip has no Info.plist."
plist() { "$PB" -c "Print :$1" "$INFO" 2>/dev/null || true; }
NAME="$(plist CFBundleName)"
BUILD="$(plist CFBundleVersion)"
SHORT="$(plist CFBundleShortVersionString)"
APPKEY="$(plist SUPublicEDKey)"
[ -n "$NAME" ] || die "The app has no CFBundleName."
case "$BUILD" in ''|*[!0-9]*) die "CFBundleVersion must be a whole number. It is '$BUILD'." ;; esac
[ -n "$APPKEY" ] || die "SUPublicEDKey is missing: the app in the zip was built with no update settings (no update feature). Build it again with UPDATE_FEED_URL and UPDATE_PUBLIC_ED_KEY set."
SAFE_NAME="$(printf '%s' "$NAME" | tr -c 'A-Za-z0-9._-' '-')"
ARCHIVE="$SAFE_NAME-$BUILD.zip"
if [ "$PRINT_NAME" -eq 1 ]; then echo "$ARCHIVE"; exit 0; fi
echo "App: $NAME $SHORT (build $BUILD)"

# 2. The key in the app must match the signing key.
if [ -n "$ACCOUNT" ]; then
  KEYPUB="$("$BIN/generate_keys" --account "$ACCOUNT" -p 2>/dev/null | tail -n 1 | tr -d '[:space:]')" || KEYPUB=""
  [ -n "$KEYPUB" ] || die "No signing key found for Keychain account '$ACCOUNT'. Run generate_keys --account '$ACCOUNT' first."
else
  KEYPUB="$(python3 -I "$HERE/lib/ed25519_public_key.py" "$KEYFILE")" || die "Cannot read the key file. It must hold base64 of a 32-byte seed."
fi
if [ "$KEYPUB" != "$APPKEY" ]; then
  die "The signing key and SUPublicEDKey in the app are different. Updates signed with this key would be refused by the app. App key: $APPKEY. Signing key: $KEYPUB."
fi

# 3. Compare with the live feed.
if [ "$CHECK_ONLY" -eq 0 ]; then mkdir -p "$OUT"; fi
FEED_CHECKED=0
if [ -n "$FEED" ]; then
  CODE="$(curl -sSL --max-time 30 -o "$WORK/feed.xml" -w '%{http_code}' "$FEED")" || CODE="000"
  case "$CODE" in
    404)
      echo "note: the feed returned 404. This is the first release."
      ;;
    200)
      xmllint --noout "$WORK/feed.xml" 2>/dev/null || die "The feed is not valid XML: $FEED"
      MAX=0
      for v in $(grep -Eo 'sparkle:version(>|=")[0-9]+' "$WORK/feed.xml" | sed 's/.*[>"]//'); do
        if [ "$v" -gt "$MAX" ]; then MAX="$v"; fi
      done
      if [ "$BUILD" -le "$MAX" ]; then
        die "Build $BUILD is not higher than build $MAX in the feed. Raise CFBundleVersion and build again."
      fi
      if grep -q '<item[ >]' "$WORK/feed.xml"; then
        echo "Feed check: build $BUILD is higher than $MAX in the feed."
        if [ "$CHECK_ONLY" -eq 0 ] && [ ! -f "$OUT/appcast.xml" ]; then cp "$WORK/feed.xml" "$OUT/appcast.xml"; fi
      else
        # A placeholder feed (uploaded one time to get the feed address) has no
        # items. generate_appcast cannot read such a file, so it is not kept.
        echo "note: the feed has no items. This is the first release."
      fi
      ;;
    *) die "Could not read the feed (HTTP $CODE): $FEED" ;;
  esac
  # Here the live feed was read, and it does not hold this build number.
  FEED_CHECKED=1
fi

if [ "$CHECK_ONLY" -eq 1 ]; then echo "Checks passed. Nothing was written."; exit 0; fi

# 4. Put the zip in the folder.
if [ -n "$DLURL" ]; then
  for other in "$OUT"/*.zip; do
    [ -e "$other" ] || continue
    [ "$(basename "$other")" = "$ARCHIVE" ] || die "With --download-url the folder must hold only this release zip. Found $other. Use an empty folder."
  done
fi
if [ -e "$OUT/$ARCHIVE" ]; then
  if ! cmp -s "$ZIP" "$OUT/$ARCHIVE"; then
    if [ "$FEED_CHECKED" -eq 1 ]; then
      # The live feed does not hold this build number (the checks above passed),
      # so the old local archive was never published. Replace it.
      cp "$ZIP" "$OUT/$ARCHIVE"
      echo "note: $OUT/$ARCHIVE was replaced. The live feed does not hold build $BUILD."
    else
      die "$OUT/$ARCHIVE exists with other content. A published build number must not change. If this build was never published, delete that file and run again. Or give --feed-url: then the script replaces the file when the live feed does not hold this build. Otherwise raise the build number."
    fi
  fi
else
  cp "$ZIP" "$OUT/$ARCHIVE"
fi

# 5. Make the appcast.
# generate_appcast knows only a prefix. With --download-url it gets a fixed
# placeholder prefix. The item URL is then replaced and the feed is signed again.
GEN_PREFIX="$PREFIX"
PLACEHOLDER="https://placeholder.example.org/"
if [ -n "$DLURL" ]; then GEN_PREFIX="$PLACEHOLDER"; fi
KEYARGS=()
if [ -n "$ACCOUNT" ]; then KEYARGS=(--account "$ACCOUNT"); else KEYARGS=(--ed-key-file "$KEYFILE"); fi
"$BIN/generate_appcast" "${KEYARGS[@]}" \
  --download-url-prefix "${GEN_PREFIX%/}/" \
  --maximum-deltas 0 \
  --maximum-versions "${KEEP:-0}" \
  "$OUT"
APPCAST="$OUT/appcast.xml"
[ -f "$APPCAST" ] || die "generate_appcast wrote no appcast.xml."

# 6. Check the result.
xmllint --noout "$APPCAST" || die "The new appcast is not valid XML."
grep -q 'sparkle-signatures:' "$APPCAST" || die "The new appcast has no feed signature. generate_appcast signs the feed only when the app in the zip has SURequireSignedFeed (true) in its Info.plist. Build the app with write-update-keys.sh and make the zip again."
if [ -n "$DLURL" ]; then
  # sign_update replaces the old signature block of an XML feed.
  PLACEHOLDER_URL="$PLACEHOLDER$ARCHIVE" REAL_URL="$DLURL" python3 -I - "$APPCAST" <<'PY' || die "Could not put --download-url into the appcast."
import os, sys
from xml.sax.saxutils import escape
path = sys.argv[1]
old = 'url="%s"' % escape(os.environ["PLACEHOLDER_URL"], {'"': "&quot;"})
new = 'url="%s"' % escape(os.environ["REAL_URL"], {'"': "&quot;"})
text = open(path, encoding="utf-8").read()
if text.count(old) != 1:
    sys.exit(1)
open(path, "w", encoding="utf-8").write(text.replace(old, new))
PY
  if [ -n "$ACCOUNT" ]; then
    "$BIN/sign_update" --account "$ACCOUNT" "$APPCAST" >/dev/null || die "sign_update could not sign the appcast again."
  else
    "$BIN/sign_update" --ed-key-file "$KEYFILE" "$APPCAST" >/dev/null || die "sign_update could not sign the appcast again."
  fi
fi
if [ -n "$ACCOUNT" ]; then
  "$BIN/sign_update" --verify --account "$ACCOUNT" "$APPCAST" >/dev/null || die "The feed signature of appcast.xml is not valid."
else
  "$BIN/sign_update" --verify --ed-key-file "$KEYFILE" "$APPCAST" >/dev/null || die "The feed signature of appcast.xml is not valid."
fi
xmllint --noout "$APPCAST" || die "The new appcast is not valid XML."
ITEM="//item[*[local-name()='version']='$BUILD']"
GOT_URL="$(xmllint --xpath "string($ITEM/enclosure/@url)" "$APPCAST")"
GOT_SIG="$(xmllint --xpath "string($ITEM/enclosure/@*[local-name()='edSignature'])" "$APPCAST")"
[ -n "$GOT_URL" ] || die "The new appcast has no item for build $BUILD."
[ -n "$GOT_SIG" ] || die "The item for build $BUILD has no sparkle:edSignature."
WANT_URL="${PREFIX%/}/$ARCHIVE"
if [ -n "$DLURL" ]; then WANT_URL="$DLURL"; fi
[ "$GOT_URL" = "$WANT_URL" ] || die "The item URL is '$GOT_URL'. Expected '$WANT_URL'."
if [ -n "$ACCOUNT" ]; then
  "$BIN/sign_update" --verify --account "$ACCOUNT" "$OUT/$ARCHIVE" "$GOT_SIG" >/dev/null || die "sign_update --verify failed for $ARCHIVE."
else
  "$BIN/sign_update" --verify --ed-key-file "$KEYFILE" "$OUT/$ARCHIVE" "$GOT_SIG" >/dev/null || die "sign_update --verify failed for $ARCHIVE."
fi
echo "Verified: build $BUILD has a signature, the right URL, the zip passes sign_update --verify, and the feed signature is valid."
echo
echo "Upload these two files:"
echo "  1. $OUT/$ARCHIVE"
echo "  2. $APPCAST"
echo "Upload the zip first. Upload appcast.xml last. The feed is the switch that users see."
if [ -d "$OUT/old_updates" ]; then echo "Do not upload $OUT/old_updates/."; fi
