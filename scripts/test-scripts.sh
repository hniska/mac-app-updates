#!/usr/bin/env bash
# Test runner for the scripts in this folder.
#
# What it does: runs each script in a temp folder and counts pass and fail.
# Why: the scripts sign and publish apps. A silent mistake is costly.
# Rules: it runs offline (a local server on 127.0.0.1 only). It needs no
# signing identity (ad-hoc only). It never uses the login Keychain to sign.
#
# Usage: scripts/test-scripts.sh [--help]
set -euo pipefail

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
WUK="$HERE/write-update-keys.sh"
EMBED="$HERE/embed-sparkle.sh"
TOOLS="$HERE/sparkle-tools.sh"
APPCAST="$HERE/make-appcast.sh"
PUBLISH="$HERE/publish-update.sh"
PUBKEY_PY="$HERE/lib/ed25519_public_key.py"
PB=/usr/libexec/PlistBuddy

T="$(mktemp -d)"
SERVER_PID=""
cleanup() {
  if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; fi
  rm -rf "$T"
}
trap cleanup EXIT

PASS=0
FAIL=0
RC=0
OUT=""

ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; if [ -n "${2:-}" ]; then echo "       $2"; fi; }

# run CMD...: run a command, keep its exit code in RC and its output in OUT.
run() {
  set +e
  OUT="$("$@" 2>&1)"
  RC=$?
  set -e
}
expect_rc() { # NAME WANTED
  if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1" "exit $RC, wanted $2. Output: $OUT"; fi
}
expect_fail() { # NAME
  if [ "$RC" -ne 0 ]; then ok "$1"; else bad "$1" "exit 0, wanted failure. Output: $OUT"; fi
}
expect_out() { # NAME TEXT
  case "$OUT" in
    *"$2"*) ok "$1" ;;
    *) bad "$1" "output has no '$2'. Output: $OUT" ;;
  esac
}
expect_eq() { # NAME ACTUAL WANTED
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', wanted '$3'"; fi
}
expect_true() { # NAME CMD...
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name" "check failed: $*"; fi
}
expect_false() { # NAME CMD...
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then bad "$name" "check passed, wanted failure: $*"; else ok "$name"; fi
}

new_plist() { plutil -create xml1 "$1"; }
pb_get() { "$PB" -c "Print :$2" "$1" 2>/dev/null; }

KEY32="$(printf '%032d' 0 | base64)"
KEY31="$(printf '%031d' 0 | base64)"
KEY33="$(printf '%033d' 0 | base64)"
FEED="https://updates.example.test/appcast.xml"

echo "== write-update-keys"
D="$T/wuk"; mkdir -p "$D"
P="$D/Info.plist"

new_plist "$P"
run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P"
expect_rc "none set: exit 0" 0
expect_out "none set: says no update feature" "No update settings. This build has no update feature."
expect_false "none set: writes nothing" "$PB" -c "Print :SUFeedURL" "$P"
expect_false "none set: no SUVerifyUpdateBeforeExtraction" "$PB" -c "Print :SUVerifyUpdateBeforeExtraction" "$P"
expect_false "none set: no SURequireSignedFeed" "$PB" -c "Print :SURequireSignedFeed" "$P"

run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P" --require
expect_rc "none set with --require: exit 1" 1

run env -u UPDATE_PUBLIC_ED_KEY UPDATE_FEED_URL="$FEED" "$WUK" "$P"
expect_rc "only feed: exit 1" 1
expect_out "only feed: names missing key" "UPDATE_PUBLIC_ED_KEY"

# An inline comment in the env file is not supported. It must fail early.
printf 'UPDATE_FEED_URL=%s   # my feed\nUPDATE_PUBLIC_ED_KEY=%s\n' "$FEED" "$KEY32" > "$D/inline.env"
new_plist "$P"
run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P" --env-file "$D/inline.env"
expect_rc "env file inline comment: exit 1" 1
expect_out "env file inline comment: message" "Comments must be on their own line"
expect_out "env file inline comment: names the variable" "UPDATE_FEED_URL"
printf '# my feed\nUPDATE_FEED_URL=%s\nUPDATE_PUBLIC_ED_KEY=%s\n' "$FEED" "$KEY32" > "$D/own.env"
new_plist "$P"
run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P" --env-file "$D/own.env"
expect_rc "env file comment on own line: exit 0" 0
printf 'UPDATE_FEED_URL=%s#frag\nUPDATE_PUBLIC_ED_KEY=%s\n' "$FEED" "$KEY32" > "$D/hash.env"
new_plist "$P"
run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P" --env-file "$D/hash.env"
expect_false "env file hash with no space: not an inline comment" bash -c "echo '$OUT' | grep -q 'own line'"
new_plist "$P"

run env -u UPDATE_FEED_URL UPDATE_PUBLIC_ED_KEY="$KEY32" "$WUK" "$P"
expect_rc "only key: exit 1" 1
expect_out "only key: names missing feed" "UPDATE_FEED_URL"

for bad_feed in "http://example.com/a.xml" "ftp://example.com/a.xml" "https://" "https:///path" "example.com/a.xml"; do
  run env UPDATE_FEED_URL="$bad_feed" UPDATE_PUBLIC_ED_KEY="$KEY32" "$WUK" "$P"
  expect_rc "bad feed '$bad_feed': exit 1" 1
done
for bad_key in "not base64 !!" "$KEY31" "$KEY33"; do
  run env UPDATE_FEED_URL="$FEED" UPDATE_PUBLIC_ED_KEY="$bad_key" "$WUK" "$P"
  expect_rc "bad key '${bad_key:0:14}': exit 1" 1
done
expect_false "bad input leaves plist untouched" "$PB" -c "Print :SUFeedURL" "$P"

run env UPDATE_FEED_URL="$FEED" UPDATE_PUBLIC_ED_KEY="$KEY32" "$WUK" "$P"
expect_rc "both valid: exit 0" 0
expect_eq "SUFeedURL" "$(pb_get "$P" SUFeedURL)" "$FEED"
expect_eq "SUPublicEDKey" "$(pb_get "$P" SUPublicEDKey)" "$KEY32"
expect_eq "SUEnableAutomaticChecks" "$(pb_get "$P" SUEnableAutomaticChecks)" "true"
expect_eq "SUAllowsAutomaticUpdates" "$(pb_get "$P" SUAllowsAutomaticUpdates)" "false"
expect_eq "SUVerifyUpdateBeforeExtraction" "$(pb_get "$P" SUVerifyUpdateBeforeExtraction)" "true"
expect_eq "SURequireSignedFeed" "$(pb_get "$P" SURequireSignedFeed)" "true"
expect_true "SUVerifyUpdateBeforeExtraction is a bool" bash -c "plutil -extract SUVerifyUpdateBeforeExtraction xml1 -o - '$P' | grep -q '<true/>'"
expect_true "SURequireSignedFeed is a bool" bash -c "plutil -extract SURequireSignedFeed xml1 -o - '$P' | grep -q '<true/>'"
expect_true "SUEnableAutomaticChecks is a bool" bash -c "plutil -extract SUEnableAutomaticChecks xml1 -o - '$P' | grep -q '<true/>'"
expect_true "SUAllowsAutomaticUpdates is a bool" bash -c "plutil -extract SUAllowsAutomaticUpdates xml1 -o - '$P' | grep -q '<false/>'"
expect_false "https feed: no ATS key" "$PB" -c "Print :NSAppTransportSecurity" "$P"
cp "$P" "$D/before.plist"
run env UPDATE_FEED_URL="$FEED" UPDATE_PUBLIC_ED_KEY="$KEY32" "$WUK" "$P"
expect_rc "second run: exit 0" 0
expect_true "idempotent: same plist" cmp -s "$P" "$D/before.plist"

# environment beats file, per variable
cat > "$D/a.env" <<EOF
UPDATE_FEED_URL=https://file.example.test/a.xml
UPDATE_PUBLIC_ED_KEY=$KEY32
EOF
new_plist "$P"
run env UPDATE_FEED_URL="https://env.example.test/a.xml" "$WUK" "$P" --env-file "$D/a.env"
expect_rc "env beats file: exit 0" 0
expect_eq "env wins for feed" "$(pb_get "$P" SUFeedURL)" "https://env.example.test/a.xml"
expect_eq "file fills key" "$(pb_get "$P" SUPublicEDKey)" "$KEY32"

# file alone
new_plist "$P"
run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P" --env-file "$D/a.env"
expect_rc "file alone: exit 0" 0
expect_eq "file alone: feed" "$(pb_get "$P" SUFeedURL)" "https://file.example.test/a.xml"

# missing file is not an error
new_plist "$P"
run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P" --env-file "$D/missing.env"
expect_rc "missing env file: exit 0" 0

# quotes, export, comments, unknown keys
cat > "$D/b.env" <<EOF
# a comment

OTHER_KEY=ignored
export UPDATE_FEED_URL="https://quoted.example.test/a.xml"
UPDATE_PUBLIC_ED_KEY='$KEY32'
EOF
new_plist "$P"
run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P" --env-file "$D/b.env"
expect_rc "quotes and export: exit 0" 0
expect_eq "double quotes removed" "$(pb_get "$P" SUFeedURL)" "https://quoted.example.test/a.xml"
expect_eq "single quotes removed" "$(pb_get "$P" SUPublicEDKey)" "$KEY32"

# loopback http
new_plist "$P"
run env UPDATE_FEED_URL="http://127.0.0.1:8123/appcast.xml" UPDATE_PUBLIC_ED_KEY="$KEY32" "$WUK" "$P"
expect_rc "loopback http: exit 0" 0
expect_out "loopback http: warns about test build" "test build"
expect_eq "loopback http: ATS key" "$(pb_get "$P" NSAppTransportSecurity:NSAllowsLocalNetworking)" "true"
new_plist "$P"
run env UPDATE_FEED_URL="http://localhost/appcast.xml" UPDATE_PUBLIC_ED_KEY="$KEY32" "$WUK" "$P"
expect_rc "localhost http: exit 0" 0
run env UPDATE_FEED_URL="http://127.0.0.1.evil.test/a.xml" UPDATE_PUBLIC_ED_KEY="$KEY32" "$WUK" "$P"
expect_rc "look-alike loopback host: exit 1" 1

# the env file is parsed, never run
MARK="$T/wuk-marker"
rm -f "$MARK"
cat > "$D/c.env" <<EOF
UPDATE_FEED_URL=\$(touch $MARK)
UPDATE_PUBLIC_ED_KEY=$KEY32
EOF
run env -u UPDATE_FEED_URL -u UPDATE_PUBLIC_ED_KEY "$WUK" "$P" --env-file "$D/c.env"
expect_rc "shell text in file: exit 1 (bad feed)" 1
expect_false "shell text in file is not run" test -e "$MARK"
expect_false "output does not print file text" bash -c "echo \"$OUT\" | grep -q '$KEY32'"

echo "== sparkle-tools"
run "$TOOLS" --build-dir "$REPO/.build"
expect_rc "finds bin folder" 0
expect_true "bin folder has sign_update" test -x "$OUT/sign_update"
BIN="$OUT"
run "$TOOLS" --build-dir "$REPO/.build" --framework
expect_rc "finds framework" 0
expect_true "framework has Versions/Current" test -L "$OUT/Versions/Current"
FRAMEWORK="$OUT"
run env SPARKLE_BIN="$BIN" "$TOOLS" --build-dir "$T/nowhere"
expect_rc "SPARKLE_BIN wins" 0
expect_eq "SPARKLE_BIN value" "$OUT" "$BIN"
mkdir -p "$T/empty-build"
run env -u SPARKLE_BIN "$TOOLS" --build-dir "$T/empty-build"
expect_fail "empty build dir fails"
expect_out "empty build dir: tells what to do" "swift package resolve"
mkdir -p "$T/find-build/deep/artifacts/other/bin"
cp "$BIN/sign_update" "$T/find-build/deep/artifacts/other/bin/sign_update"
run env -u SPARKLE_BIN "$TOOLS" --build-dir "$T/find-build"
expect_rc "find fallback: exit 0" 0
expect_true "find fallback: right folder" test -x "$OUT/sign_update"

echo "== embed-sparkle"
make_app() { # DIR NAME
  local app="$1/$2.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  cp /usr/bin/true "$app/Contents/MacOS/$2"
  cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$2</string>
<key>CFBundleIdentifier</key><string>test.example.$2</string>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
</dict></plist>
EOF
  echo "$app"
}
E="$T/embed"; mkdir -p "$E"
APP="$(make_app "$E" Fake)"
FW="$APP/Contents/Frameworks/Sparkle.framework"
run "$EMBED" "$APP" --framework "$FRAMEWORK" --identity -
expect_rc "embed ad-hoc: exit 0" 0
expect_true "framework copied" test -d "$FW/Versions/B"
expect_true "symlink Versions/Current kept" test -L "$FW/Versions/Current"
expect_true "symlink Sparkle kept" test -L "$FW/Sparkle"
expect_false "XPC folder removed" test -e "$FW/Versions/B/XPCServices"
expect_false "XPC symlink removed" test -L "$FW/XPCServices"
expect_true "framework verifies (strict)" codesign --verify --strict "$FW"
# Ad-hoc: no hardened runtime. Library validation would refuse an ad-hoc framework.
expect_false "ad-hoc: Autoupdate has no hardened runtime" bash -c "codesign -dvv '$FW/Versions/B/Autoupdate' 2>&1 | grep -q 'flags=.*runtime'"
expect_false "ad-hoc: Updater.app has no hardened runtime" bash -c "codesign -dvv '$FW/Versions/B/Updater.app' 2>&1 | grep -q 'flags=.*runtime'"
expect_false "ad-hoc: framework has no hardened runtime" bash -c "codesign -dvv '$FW' 2>&1 | grep -q 'flags=.*runtime'"
expect_true "ad-hoc: framework is ad-hoc signed" bash -c "codesign -dvv '$FW' 2>&1 | grep -q 'flags=0x2(adhoc)'"
# A real identity keeps the hardened runtime. A stub codesign records the arguments.
STUB="$T/stub-bin"; mkdir -p "$STUB"
cat > "$STUB/codesign" <<'STUBEOF'
#!/bin/sh
echo "$@" >> "$CODESIGN_LOG"
exit 0
STUBEOF
chmod +x "$STUB/codesign"
APPR="$(make_app "$E" FakeReal)"
export CODESIGN_LOG="$T/codesign.log"; : > "$CODESIGN_LOG"
run env PATH="$STUB:$PATH" "$EMBED" "$APPR" --framework "$FRAMEWORK" --identity "Fake Identity" --no-timestamp
expect_rc "real identity (stub codesign): exit 0" 0
expect_eq "real identity: every sign call has --options runtime" \
  "$(grep -c -- '--sign' "$CODESIGN_LOG")" "$(grep -c -- '--options runtime' "$CODESIGN_LOG")"
expect_true "real identity: sign calls happened" grep -q -- '--sign Fake Identity' "$CODESIGN_LOG"
codesign -s - -f "$APP" >/dev/null 2>&1
expect_true "outer app verifies (deep, strict)" codesign --verify --deep --strict "$APP"
run "$EMBED" "$APP" --framework "$FRAMEWORK" --identity -
expect_rc "second run: exit 0" 0
expect_true "second run: framework verifies" codesign --verify --strict "$FW"
run "$EMBED" "$E/Missing.app" --framework "$FRAMEWORK" --identity -
expect_fail "missing app fails"
run "$EMBED" "$APP" --framework "$T/no-such.framework" --identity -
expect_fail "missing framework fails"

APP2="$(make_app "$E" Fake2)"
FW2="$APP2/Contents/Frameworks/Sparkle.framework"
run "$EMBED" "$APP2" --framework "$FRAMEWORK" --identity - --keep-xpc
expect_rc "keep-xpc: exit 0" 0
expect_true "keep-xpc: Installer.xpc kept" test -d "$FW2/Versions/B/XPCServices/Installer.xpc"
expect_true "keep-xpc: Downloader.xpc kept" test -d "$FW2/Versions/B/XPCServices/Downloader.xpc"
expect_true "keep-xpc: XPC symlink kept" test -L "$FW2/XPCServices"
expect_true "keep-xpc: Installer.xpc verifies" codesign --verify --strict "$FW2/Versions/B/XPCServices/Installer.xpc"
expect_true "keep-xpc: Downloader.xpc verifies" codesign --verify --strict "$FW2/Versions/B/XPCServices/Downloader.xpc"
expect_true "keep-xpc: framework verifies" codesign --verify --strict "$FW2"
run "$EMBED" "$APP2" --framework "$FRAMEWORK" --identity - --keep-xpc
expect_rc "keep-xpc second run: exit 0" 0

echo "== make-appcast"
K="$T/appcast"; mkdir -p "$K"
openssl rand -base64 32 > "$K/key"
openssl rand -base64 32 > "$K/other-key"
PUB="$(python3 -I "$PUBKEY_PY" "$K/key")"
expect_eq "public key helper: 44 chars" "${#PUB}" "44"

# make_zip NAME BUILD [SHORT] [PUBKEY] [nosign] -> path of a zip with a fake app
# The app has SURequireSignedFeed, so generate_appcast signs the feed.
# With "nosign" the app has no SURequireSignedFeed.
make_zip() {
  local name="$1" build="$2" short="${3:-1.0.$2}" pub="${4-$PUB}" nosign="${5:-}"
  local d="$K/src-$name-$build-$short$nosign"
  rm -rf "$d"; mkdir -p "$d"
  local app
  app="$(make_app "$d" "$name")"
  "$PB" -c "Set :CFBundleVersion $build" -c "Set :CFBundleShortVersionString $short" "$app/Contents/Info.plist"
  if [ -n "$pub" ]; then "$PB" -c "Add :SUPublicEDKey string $pub" "$app/Contents/Info.plist"; fi
  if [ -z "$nosign" ]; then "$PB" -c "Add :SURequireSignedFeed bool true" "$app/Contents/Info.plist"; fi
  codesign -s - -f "$app" >/dev/null 2>&1
  (cd "$d" && ditto -c -k --keepParent "$name.app" "$d/$name.zip")
  echo "$d/$name.zip"
}
items() { grep -c '<item>' "$1/appcast.xml" || true; }
versions() { grep -o '<sparkle:version>[0-9]*<' "$1/appcast.xml" | tr -dc '0-9\n' | tr '\n' ' '; }
PREFIX="https://downloads.example.test/app"

Z1000="$(make_zip MyApp 1000)"
Z1001="$(make_zip MyApp 1001)"
O="$K/out"
run "$APPCAST" --zip "$Z1000" --out "$O" --download-url-prefix "$PREFIX" --ed-key-file "$K/key"
expect_rc "first release: exit 0" 0
expect_eq "first release: 1 item" "$(items "$O")" "1"
expect_true "first release: archive copied" test -f "$O/MyApp-1000.zip"
expect_true "first release: edSignature" grep -q 'sparkle:edSignature=' "$O/appcast.xml"
expect_true "first release: URL" grep -q "url=\"$PREFIX/MyApp-1000.zip\"" "$O/appcast.xml"
expect_out "prints upload rule" "Upload the zip first. Upload appcast.xml last."

run "$APPCAST" --zip "$Z1001" --out "$O" --download-url-prefix "$PREFIX/" --ed-key-file "$K/key"
expect_rc "second release: exit 0" 0
expect_eq "second release: 2 items" "$(items "$O")" "2"
expect_eq "second release: newest first" "$(versions "$O")" "1001 1000 "
expect_true "second release: old archive stays" test -f "$O/MyApp-1000.zip"

# local server for feeds
mkdir -p "$K/www/served"
cp "$O/appcast.xml" "$K/www/served/appcast.xml"
PORT="$(python3 -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')"
python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$K/www" >/dev/null 2>&1 &
SERVER_PID=$!
n=0
until curl -fsS -o /dev/null "http://127.0.0.1:$PORT/served/appcast.xml" 2>/dev/null; do
  n=$((n + 1))
  if [ "$n" -gt 50 ]; then echo "test server did not start" >&2; exit 1; fi
  sleep 0.1
done
SERVED="http://127.0.0.1:$PORT/served/appcast.xml"

Z0999="$(make_zip MyApp 999)"
O2="$K/out-low"
run "$APPCAST" --zip "$Z0999" --out "$O2" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "$SERVED"
expect_fail "lower build than feed: refused"
expect_out "lower build: message names builds" "1001"
run "$APPCAST" --zip "$Z1001" --out "$O2" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "$SERVED"
expect_fail "same build as feed: refused"

Z1002="$(make_zip MyApp 1002)"
O3="$K/out-next"
run "$APPCAST" --zip "$Z1002" --out "$O3" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "$SERVED"
expect_rc "higher build than feed: exit 0" 0
expect_eq "feed items kept, new one added" "$(versions "$O3")" "1002 1001 1000 "
expect_true "feed fetch: only new archive in out dir" test ! -e "$O3/MyApp-1001.zip"

O4="$K/out-first"
run "$APPCAST" --zip "$Z1000" --out "$O4" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "http://127.0.0.1:$PORT/none/appcast.xml"
expect_rc "feed 404 = first release: exit 0" 0
expect_out "feed 404: note" "first release"
expect_eq "feed 404: 1 item" "$(items "$O4")" "1"

# A feed with no items (the placeholder that a builder uploads one time to get
# the feed address) is a first release too. It must not go into the new feed.
mkdir -p "$K/www/empty"
printf '<?xml version="1.0"?>\n<rss version="2.0"><channel><title>placeholder</title></channel></rss>\n' > "$K/www/empty/appcast.xml"
O5="$K/out-empty"
run "$APPCAST" --zip "$Z1000" --out "$O5" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "http://127.0.0.1:$PORT/empty/appcast.xml"
expect_rc "feed with no items = first release: exit 0" 0
expect_out "feed with no items: note" "first release"
expect_eq "feed with no items: 1 item" "$(items "$O5")" "1"
expect_true "feed with no items: feed signature verifies" "$BIN/sign_update" --verify --ed-key-file "$K/key" "$O5/appcast.xml"

run "$APPCAST" --zip "$Z1000" --out "$K/out-down" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "http://127.0.0.1:1/appcast.xml"
expect_fail "feed unreachable: error"

ZNOKEY="$(make_zip NoKey 1000 1.0 "")"
run "$APPCAST" --zip "$ZNOKEY" --out "$K/out-nokey" --download-url-prefix "$PREFIX" --ed-key-file "$K/key"
expect_fail "no SUPublicEDKey: refused"
expect_out "no SUPublicEDKey: message" "no update settings"

mkdir -p "$K/out-diff"
echo "different bytes" > "$K/out-diff/MyApp-1000.zip"
run "$APPCAST" --zip "$Z1000" --out "$K/out-diff" --download-url-prefix "$PREFIX" --ed-key-file "$K/key"
expect_fail "replacing a different archive: refused"
expect_eq "refused: old archive unchanged" "$(cat "$K/out-diff/MyApp-1000.zip")" "different bytes"
expect_out "refused: message says how to go on" "delete"

# Same build number, other zip bytes, never published: the live feed does not hold it.
Z1003A="$(make_zip MyApp 1003 1.0.3a)"
Z1003B="$(make_zip MyApp 1003 1.0.3b)"
expect_true "test setup: the two 1003 zips differ" bash -c "! cmp -s '$Z1003A' '$Z1003B'"
O6="$K/out-redo"
run "$APPCAST" --zip "$Z1003A" --out "$O6" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "$SERVED"
expect_rc "redo: first run exit 0" 0
run "$APPCAST" --zip "$Z1003B" --out "$O6" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "$SERVED"
expect_rc "redo with feed-url: other bytes replace the unpublished archive" 0
expect_out "redo: one-line note" "replaced"
expect_true "redo: archive holds the new bytes" cmp -s "$Z1003B" "$O6/MyApp-1003.zip"
expect_eq "redo: still one item for 1003" "$(versions "$O6")" "1003 1001 1000 "
expect_true "redo: feed signature verifies" "$BIN/sign_update" --verify --ed-key-file "$K/key" "$O6/appcast.xml"
# Without --feed-url the refusal stays.
O7="$K/out-redo-nofeed"
run "$APPCAST" --zip "$Z1003A" --out "$O7" --download-url-prefix "$PREFIX" --ed-key-file "$K/key"
expect_rc "redo no feed: first run exit 0" 0
run "$APPCAST" --zip "$Z1003B" --out "$O7" --download-url-prefix "$PREFIX" --ed-key-file "$K/key"
expect_fail "redo without feed-url: refused"
expect_true "redo without feed-url: archive unchanged" cmp -s "$Z1003A" "$O7/MyApp-1003.zip"
# A leftover archive of the same build in old_updates/ must not break the run.
O8="$K/out-redo-old"
mkdir -p "$O8/old_updates"
echo "old leftover" > "$O8/old_updates/MyApp-1003.zip"
run "$APPCAST" --zip "$Z1003A" --out "$O8" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "$SERVED"
expect_rc "old_updates leftover: first run exit 0" 0
run "$APPCAST" --zip "$Z1003B" --out "$O8" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --feed-url "$SERVED"
expect_rc "old_updates leftover: redo exit 0" 0
expect_eq "old_updates leftover: one item for 1003" "$(versions "$O8")" "1003 1001 1000 "

run "$APPCAST" --zip "$Z1000" --out "$K/out-wrongkey" --download-url-prefix "$PREFIX" --ed-key-file "$K/other-key"
expect_fail "key file does not match app key: refused"
expect_out "key mismatch: message" "refused"

run "$APPCAST" --zip "$Z1000" --out "$K/out-acct" --download-url-prefix "$PREFIX" --account "no-such-account-$$"
expect_fail "unknown Keychain account: error"

# Z1000 content is already in $O: running again with the same zip is allowed
run "$APPCAST" --zip "$Z1000" --out "$K/out-keep" --download-url-prefix "$PREFIX" --ed-key-file "$K/key" --keep 2
expect_rc "--keep accepted: exit 0" 0

# feed signature
expect_true "first release: feed has a signature block" grep -q 'sparkle-signatures:' "$O/appcast.xml"
expect_true "first release: feed signature verifies" "$BIN/sign_update" --verify --ed-key-file "$K/key" "$O/appcast.xml"
ZNOSIGN="$(make_zip MyApp 1000 1.0 "$PUB" nosign)"
run "$APPCAST" --zip "$ZNOSIGN" --out "$K/out-nosign" --download-url-prefix "$PREFIX" --ed-key-file "$K/key"
expect_fail "app without SURequireSignedFeed: no feed signature is an error"
expect_out "no feed signature: message names SURequireSignedFeed" "SURequireSignedFeed"

# --print-archive-name
run "$APPCAST" --zip "$Z1001" --print-archive-name
expect_rc "print-archive-name: exit 0" 0
expect_eq "print-archive-name: name" "$OUT" "MyApp-1001.zip"
expect_false "print-archive-name: writes no folder" test -e "$K/print-out"

# --check-only
run "$APPCAST" --zip "$Z1001" --check-only --ed-key-file "$K/key"
expect_rc "check-only: exit 0" 0
run "$APPCAST" --zip "$Z1001" --check-only --ed-key-file "$K/other-key"
expect_fail "check-only: key mismatch refused"
run "$APPCAST" --zip "$Z1001" --check-only --ed-key-file "$K/key" --feed-url "$SERVED"
expect_fail "check-only: build not higher than feed refused"

# --download-url
run "$APPCAST" --zip "$Z1000" --out "$K/out-u0" --ed-key-file "$K/key"
expect_rc "no url option: exit 2" 2
run "$APPCAST" --zip "$Z1000" --out "$K/out-u0" --ed-key-file "$K/key" --download-url "https://downloads.example.test/a.zip" --download-url-prefix "$PREFIX"
expect_rc "both url options: exit 2" 2
run "$APPCAST" --zip "$Z1000" --out "$K/out-u0" --ed-key-file "$K/key" --download-url "http://downloads.example.test/a.zip"
expect_fail "download-url http, not loopback: refused"
run "$APPCAST" --zip "$Z1000" --out "$K/out-u0" --ed-key-file "$K/key" --download-url "ftp://downloads.example.test/a.zip"
expect_fail "download-url ftp: refused"
run "$APPCAST" --zip "$Z1000" --out "$K/out-u0" --ed-key-file "$K/key" --download-url "https://downloads.example.test/my app.zip"
expect_fail "download-url with a space: refused"

UL="https://downloads.example.test/get/abc123?rlkey=k1&dl=1"
O5="$K/out-url"
run "$APPCAST" --zip "$Z1000" --out "$O5" --ed-key-file "$K/key" --download-url "$UL"
expect_rc "download-url with & and ?: exit 0" 0
expect_true "download-url: feed is valid XML" xmllint --noout "$O5/appcast.xml"
expect_eq "download-url: enclosure url is exact" "$(xmllint --xpath 'string(//enclosure/@url)' "$O5/appcast.xml")" "$UL"
expect_true "download-url: & is escaped in the file" grep -q 'rlkey=k1&amp;dl=1' "$O5/appcast.xml"
expect_true "download-url: feed signature verifies" "$BIN/sign_update" --verify --ed-key-file "$K/key" "$O5/appcast.xml"
expect_true "download-url: archive copied" test -f "$O5/MyApp-1000.zip"
expect_eq "download-url: one signature block" "$(grep -c 'sparkle-signatures:' "$O5/appcast.xml")" "1"
cp "$O5/appcast.xml" "$K/tampered.xml"
python3 -I -c "import sys;p=sys.argv[1];s=open(p).read();open(p,'w').write(s.replace('rlkey=k1','rlkey=k2'))" "$K/tampered.xml"
expect_false "download-url: a changed feed fails verification" "$BIN/sign_update" --verify --ed-key-file "$K/key" "$K/tampered.xml"

mkdir -p "$K/out-u2"; cp "$Z1000" "$K/out-u2/MyApp-1000.zip"; cp "$Z1001" "$K/out-u2/MyApp-1001.zip"
run "$APPCAST" --zip "$Z1001" --out "$K/out-u2" --ed-key-file "$K/key" --download-url "https://downloads.example.test/get/b.zip"
expect_fail "download-url: folder with another zip refused"
expect_out "download-url: message about the other zip" "only"

echo "== publish-update"
# The fake upload command copies the file into a folder that the local server
# serves, writes a line in a log, and prints noise lines and then the URL.
# It takes its settings from the environment. The real contract is: one
# argument, and the last non-empty line of stdout is the download URL.
FAKE="$K/fake-upload.sh"
cat > "$FAKE" <<'EOS'
#!/usr/bin/env bash
set -eu
f="$1"
base="$(basename "$f")"
[ "$#" -eq 1 ] || { echo "wrong argument count" >&2; exit 9; }
echo "$base" >> "$FAKE_LOG"
echo "uploading $base ..."
echo "https://not-the-url.example.org/ignored"
mode="${FAKE_MODE:-ok}"
case "$mode" in
  fail) echo "boom" >&2; exit 3 ;;
  nourl) echo "done, no link"; exit 0 ;;
  badurl) echo "ftp://example.org/x"; exit 0 ;;
esac
dir="$FAKE_WWW"
case "$base" in
  appcast.xml) [ -z "${FAKE_FEED_DIR:-}" ] || dir="$FAKE_FEED_DIR" ;;
  *.zip) [ "$mode" != "tamper" ] || { mkdir -p "$dir"; echo "other bytes" > "$dir/$base"; echo "$FAKE_BASE/$(basename "$dir")/$base"; echo; exit 0; } ;;
esac
mkdir -p "$dir"
cp "$f" "$dir/$base"
echo
echo "$FAKE_BASE/$(basename "$dir")/$base"
echo
EOS
chmod +x "$FAKE"
BASEURL="http://127.0.0.1:$PORT"
# pu NAME MODE [publish args...]: run publish-update.sh with the fake command
pu_case=0
pu() {
  local mode="$1"; shift
  pu_case=$((pu_case + 1))
  PU_WWW="$K/www/up$pu_case"; PU_LOG="$K/up$pu_case.log"; PU_OUT="$K/pu-out$pu_case"
  rm -rf "$PU_WWW" "$PU_LOG"; : > "$PU_LOG"
  run env FAKE_MODE="$mode" FAKE_WWW="$PU_WWW" FAKE_LOG="$PU_LOG" FAKE_BASE="$BASEURL" FAKE_FEED_DIR="${PU_FEED_DIR:-}" \
    "$PUBLISH" --zip "$PU_ZIP" --out "$PU_OUT" --upload-command "$FAKE" --ed-key-file "$K/key" "$@"
}
PU_FEED_DIR=""
PU_ZIP="$Z1000"
pu ok
expect_rc "publish: happy path exit 0" 0
expect_eq "publish: zip first, feed last" "$(tr '\n' ' ' < "$PU_LOG")" "MyApp-1000.zip appcast.xml "
expect_true "publish: zip on the host" test -f "$PU_WWW/MyApp-1000.zip"
expect_true "publish: feed on the host" test -f "$PU_WWW/appcast.xml"
expect_eq "publish: feed has the full zip URL" "$(xmllint --xpath 'string(//enclosure/@url)' "$PU_OUT/appcast.xml")" "$BASEURL/up$pu_case/MyApp-1000.zip"
expect_true "publish: feed signature verifies" "$BIN/sign_update" --verify --ed-key-file "$K/key" "$PU_OUT/appcast.xml"
expect_out "publish: prints the feed URL" "$BASEURL/up$pu_case/appcast.xml"
expect_false "publish: output has no key material" bash -c "echo \"\$0\" | grep -q '$(cat "$K/key")'" "$OUT"

pu fail
expect_rc "publish: upload command fails: exit 1" 1
expect_out "publish: upload failure message" "upload command"
expect_eq "publish: only the zip was tried" "$(tr '\n' ' ' < "$PU_LOG")" "MyApp-1000.zip "
pu nourl
expect_rc "publish: no URL: exit 1" 1
expect_out "publish: no URL message" "URL"
pu badurl
expect_rc "publish: ftp URL: exit 1" 1
expect_eq "publish: bad URL: feed not uploaded" "$(tr '\n' ' ' < "$PU_LOG")" "MyApp-1000.zip "

pu tamper
expect_rc "publish: host returns other bytes: exit 1" 1
expect_out "publish: other bytes message" "different"
expect_eq "publish: other bytes: feed not uploaded" "$(tr '\n' ' ' < "$PU_LOG")" "MyApp-1000.zip "
expect_false "publish: other bytes: no appcast.xml written" test -e "$PU_OUT/appcast.xml"

# checks before any upload
PU_ZIP="$Z1001"
pu ok --feed-url "$SERVED"
expect_rc "publish: build not higher than feed: exit 1" 1
expect_eq "publish: nothing uploaded" "$(wc -c < "$PU_LOG" | tr -d ' ')" "0"
PU_ZIP="$Z1000"
run env FAKE_LOG="$K/up-key.log" "$PUBLISH" --zip "$PU_ZIP" --out "$K/pu-out-key" --upload-command "$FAKE" --ed-key-file "$K/other-key"
expect_rc "publish: wrong key: exit 1" 1
expect_false "publish: wrong key: nothing uploaded" test -e "$K/up-key.log"

# the feed URL check after the publish
PU_ZIP="$Z1002"
pu ok --feed-url "$SERVED"
expect_rc "publish: feed URL did not get the new file: exit 1" 1
expect_out "publish: feed URL message" "feed address did not get"

mkdir -p "$K/www/livefeed"
cp "$O/appcast.xml" "$K/www/livefeed/appcast.xml"
PU_FEED_DIR="$K/www/livefeed"
pu ok --feed-url "$BASEURL/livefeed/appcast.xml"
expect_rc "publish: feed URL gets the new file: exit 0" 0
expect_eq "publish: with feed URL: order" "$(tr '\n' ' ' < "$PU_LOG")" "MyApp-1002.zip appcast.xml "
expect_eq "publish: with feed URL: old items kept" "$(versions "$PU_OUT")" "1002 1001 1000 "
PU_FEED_DIR=""

# The out folder can hold other zips: the plain build zip of the app and the
# archives of older releases. The publish must still work.
mkdir -p "$K/pu-out$((pu_case + 1))"
cp "$Z1000" "$K/pu-out$((pu_case + 1))/MyApp.zip"
cp "$Z1000" "$K/pu-out$((pu_case + 1))/MyApp-0999.zip"
PU_ZIP="$Z1000"
pu ok
expect_rc "publish: other zips in the out folder: exit 0" 0
expect_eq "publish: other zips: zip first, feed last" "$(tr '\n' ' ' < "$PU_LOG")" "MyApp-1000.zip appcast.xml "
expect_eq "publish: other zips: feed has one item" "$(versions "$PU_OUT")" "1000 "
expect_true "publish: other zips: feed signature verifies" "$BIN/sign_update" --verify --ed-key-file "$K/key" "$PU_OUT/appcast.xml"

run "$PUBLISH" --zip "$Z1000" --out "$K/pu-x" --ed-key-file "$K/key"
expect_rc "publish: no upload command: exit 2" 2
run "$PUBLISH" --zip "$Z1000" --out "$K/pu-x" --upload-command "$K/no-such-command" --ed-key-file "$K/key"
expect_fail "publish: upload command not executable: error"
expect_false "publish: bad command: nothing copied" test -e "$K/pu-x/MyApp-1000.zip"

echo "SKIPPED: positive --account case (it needs a real login Keychain key and a GUI prompt may block)."
echo
echo "passed: $PASS  failed: $FAIL"
if [ "$FAIL" -ne 0 ]; then exit 1; fi
