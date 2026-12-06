#!/usr/bin/env bash
# Upload a release zip and its signed feed with an upload command that you give.
#
# Why: some hosts give a new address to each file. The feed must hold the real
# address of the zip. So the script uploads the zip first, reads the address,
# checks that the host serves the same bytes, and only then writes and uploads
# the feed. It never uploads the feed when a step before it failed.
#
# Usage: publish-update.sh --zip FILE --out DIR --upload-command PATH
#                          (--account NAME | --ed-key-file FILE)
#                          [--feed-url URL] [--build-dir DIR] [--keep N]
#   --zip             zip of the signed app (one .app inside)
#   --out             folder for the archive and appcast.xml
#   --upload-command  path of an executable. It gets ONE argument: the path of
#                     the file to upload. It must exit 0 and print the download
#                     URL of the file as the last non-empty line of stdout
#                     (https, or http to localhost for tests). The script never
#                     runs the value through a shell.
#   --account         name of the signing key in the login Keychain
#   --ed-key-file     file with the private key (base64 of a 32-byte seed)
#   --feed-url        the live feed. Refuse when the build number is not higher.
#                     After the upload, the feed must hold the new build number.
#   --build-dir       SwiftPM build folder (default .build)
#   --keep N          keep N items in the feed (see make-appcast.sh)
#
# A host with plain addresses (a folder URL + the file name) does not need this
# script. Use make-appcast.sh with --download-url-prefix and upload by hand.
#
# Exit codes: 0 done, 1 error, 2 wrong usage.
set -euo pipefail

usage() { sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "error: $*" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/lib/url-rules.sh"

ZIP=""; OUT=""; UPLOAD=""; ACCOUNT=""; KEYFILE=""; FEED=""; BUILD_DIR=".build"; KEEP=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --zip|--out|--upload-command|--account|--ed-key-file|--feed-url|--build-dir|--keep)
      [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
      case "$1" in
        --zip) ZIP="$2" ;; --out) OUT="$2" ;; --upload-command) UPLOAD="$2" ;;
        --account) ACCOUNT="$2" ;; --ed-key-file) KEYFILE="$2" ;; --feed-url) FEED="$2" ;;
        --build-dir) BUILD_DIR="$2" ;; --keep) KEEP="$2" ;;
      esac
      shift 2 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$ZIP" ] || { echo "error: --zip is missing." >&2; exit 2; }
[ -n "$OUT" ] || { echo "error: --out is missing." >&2; exit 2; }
[ -n "$UPLOAD" ] || { echo "error: --upload-command is missing." >&2; exit 2; }
if [ -n "$ACCOUNT" ] && [ -n "$KEYFILE" ]; then echo "error: use --account or --ed-key-file, not both." >&2; exit 2; fi
if [ -z "$ACCOUNT" ] && [ -z "$KEYFILE" ]; then echo "error: give --account or --ed-key-file." >&2; exit 2; fi
[ -f "$ZIP" ] || die "Zip not found: $ZIP"
[ -f "$UPLOAD" ] && [ -x "$UPLOAD" ] || die "The upload command is not an executable file: $UPLOAD"

KEYARGS=()
if [ -n "$ACCOUNT" ]; then KEYARGS=(--account "$ACCOUNT"); else KEYARGS=(--ed-key-file "$KEYFILE"); fi
MAKE=("$HERE/make-appcast.sh")

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# upload_file FILE: run the upload command, print the URL it gives.
upload_file() {
  local file="$1" log="$WORK/upload.out" last
  "$UPLOAD" "$file" > "$log" || die "The upload command failed for $(basename "$file"). Nothing more was uploaded."
  last="$(grep -v '^[[:space:]]*$' "$log" | tail -n 1 || true)"
  last="$(printf '%s' "$last" | tr -d '\r')"
  last="${last#"${last%%[![:space:]]*}"}"
  last="${last%"${last##*[![:space:]]}"}"
  [ -n "$last" ] || die "The upload command printed no URL for $(basename "$file"). The last non-empty line of its output must be the download URL."
  local problem
  problem="$(url_problem "$last")"
  [ -z "$problem" ] || die "The last line of the upload command output is not a usable URL ($problem): $last"
  printf '%s\n' "$last"
}

# 1. Checks, before any upload.
echo "Step 1 of 6: checking the zip, the key and the feed."
if ! "${MAKE[@]}" --zip "$ZIP" --check-only "${KEYARGS[@]}" --build-dir "$BUILD_DIR" ${FEED:+--feed-url "$FEED"} > "$WORK/check.out" 2>&1; then
  sed 's/^/  /' "$WORK/check.out" >&2
  die "A check failed. Nothing was uploaded."
fi

ARCHIVE="$("${MAKE[@]}" --zip "$ZIP" --print-archive-name)"
BUILD="${ARCHIVE%.zip}"; BUILD="${BUILD##*-}"

# 2. Copy and upload the zip.
# The work is done in a private folder, because the out folder can hold other
# zips (the plain build zip, archives of older releases). Old feed items come
# from the live feed, not from old zips.
echo "Step 2 of 6: uploading $ARCHIVE."
mkdir -p "$OUT"
STAGE="$WORK/stage"
mkdir -p "$STAGE"
cp "$ZIP" "$STAGE/$ARCHIVE"
ZIP_URL="$(upload_file "$STAGE/$ARCHIVE")"
echo "  zip URL: $ZIP_URL"

# 3. The host must serve the same bytes.
echo "Step 3 of 6: downloading the zip from the host to compare it."
curl -fsSL --proto '=http,https' --max-time 300 -o "$WORK/check.zip" "$ZIP_URL" \
  || die "Could not download the zip from $ZIP_URL. The feed was not uploaded."
SUM_LOCAL="$(shasum -a 256 "$STAGE/$ARCHIVE" | cut -d' ' -f1)"
SUM_HOST="$(shasum -a 256 "$WORK/check.zip" | cut -d' ' -f1)"
[ "$SUM_LOCAL" = "$SUM_HOST" ] || die "The host serves different bytes than the local zip (local $SUM_LOCAL, host $SUM_HOST). The feed was not uploaded."
echo "  same SHA-256 on the host."

# 4. Write the signed feed.
echo "Step 4 of 6: writing the signed feed."
if ! "${MAKE[@]}" --zip "$ZIP" --out "$STAGE" --download-url "$ZIP_URL" "${KEYARGS[@]}" --build-dir "$BUILD_DIR" \
  ${FEED:+--feed-url "$FEED"} ${KEEP:+--keep "$KEEP"} > "$WORK/appcast.out" 2>&1; then
  sed 's/^/  /' "$WORK/appcast.out" >&2
  die "make-appcast.sh failed. The feed was not uploaded."
fi
cp "$STAGE/appcast.xml" "$OUT/appcast.xml"

# 5. Upload the feed.
echo "Step 5 of 6: uploading appcast.xml."
FEED_UP_URL="$(upload_file "$OUT/appcast.xml")"
echo "  feed URL from the upload command: $FEED_UP_URL"

# 6. The feed address must hold the new build.
if [ -n "$FEED" ]; then
  echo "Step 6 of 6: checking the feed address."
  curl -fsSL --proto '=http,https' --max-time 60 -o "$WORK/feed.xml" "$FEED" \
    || die "Could not download the feed from $FEED."
  grep -Eq "sparkle:version>$BUILD<" "$WORK/feed.xml" \
    || die "The feed address did not get the new file: $FEED has no build $BUILD. The upload command gave this URL for the feed: $FEED_UP_URL. If these two are different, the host made a new link. Use the old link again, or change the feed address in the app."
  echo "  $FEED has build $BUILD."
else
  echo "Step 6 of 6: skipped (no --feed-url). Check that the feed address of the app serves the file at $FEED_UP_URL."
fi
echo "Done. Build $BUILD is published."
