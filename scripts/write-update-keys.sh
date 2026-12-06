#!/usr/bin/env bash
# Write the Sparkle update settings into an Info.plist.
#
# Why: each person who builds the app sets their own feed URL and public key.
# The repo has no default host. A build with no settings has no update feature.
#
# Usage: write-update-keys.sh INFO_PLIST [--env-file FILE] [--require]
#
# Settings (environment wins over the file, one variable at a time):
#   UPDATE_FEED_URL        https URL of appcast.xml
#                          (http only for localhost or 127.0.0.1, test builds)
#   UPDATE_PUBLIC_ED_KEY   Sparkle public key: base64 of 32 bytes
#
# It also sets SUVerifyUpdateBeforeExtraction and SURequireSignedFeed to true.
# The env file is read as text. It is never run as shell code.
# Lines: KEY=value, optional "export ", optional quotes. "#" lines are comments.
#
# Exit codes: 0 done (or no settings), 1 error, 2 wrong usage.
set -euo pipefail

PB=/usr/libexec/PlistBuddy

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "error: $*" >&2; exit 1; }

PLIST=""
ENV_FILE=""
REQUIRE=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --env-file) [ $# -ge 2 ] || { echo "error: --env-file needs a value" >&2; exit 2; }; ENV_FILE="$2"; shift 2 ;;
    --require) REQUIRE=1; shift ;;
    -*) echo "error: unknown option: $1" >&2; exit 2 ;;
    *) [ -z "$PLIST" ] || { echo "error: more than one INFO_PLIST" >&2; exit 2; }; PLIST="$1"; shift ;;
  esac
done
[ -n "$PLIST" ] || { echo "error: INFO_PLIST is missing. Run with --help." >&2; exit 2; }

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# file_value NAME: print the value of NAME from the env file (last one wins).
file_value() {
  local name="$1" line key val result=""
  [ -n "$ENV_FILE" ] && [ -f "$ENV_FILE" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="$(trim "$line")"
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in
      export[[:space:]]*) line="$(trim "${line#export}")" ;;
    esac
    case "$line" in *=*) ;; *) continue ;; esac
    key="$(trim "${line%%=*}")"
    [ "$key" = "$name" ] || continue
    val="$(trim "${line#*=}")"
    case "$val" in
      \"*\") val="${val#\"}"; val="${val%\"}" ;;
      \'*\') val="${val#\'}"; val="${val%\'}" ;;
    esac
    result="$(trim "$val")"
  done < "$ENV_FILE"
  printf '%s' "$result"
}

# setting NAME: the environment wins; the file is the fallback.
setting() {
  local name="$1" val
  val="$(trim "${!name:-}")"
  if [ -z "$val" ]; then val="$(file_value "$name")"; fi
  printf '%s' "$val"
}

# An inline comment is not supported: the value would hold the comment text.
# Fail early, so a wrong feed URL does not reach the app.
check_no_inline_comment() {
  local name="$1" line val
  [ -n "$ENV_FILE" ] && [ -f "$ENV_FILE" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="$(trim "$line")"
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in
      export[[:space:]]*) line="$(trim "${line#export}")" ;;
    esac
    case "$line" in *=*) ;; *) continue ;; esac
    [ "$(trim "${line%%=*}")" = "$name" ] || continue
    val="$(trim "${line#*=}")"
    case "$val" in
      *[[:space:]]'#'*) die "$name in $ENV_FILE has a space and then '#'. Comments must be on their own line. Remove the text that follows the value." ;;
    esac
  done < "$ENV_FILE"
}
check_no_inline_comment UPDATE_FEED_URL
check_no_inline_comment UPDATE_PUBLIC_ED_KEY

FEED="$(setting UPDATE_FEED_URL)"
KEY="$(setting UPDATE_PUBLIC_ED_KEY)"

if [ -z "$FEED" ] && [ -z "$KEY" ]; then
  if [ "$REQUIRE" -eq 1 ]; then
    die "UPDATE_FEED_URL and UPDATE_PUBLIC_ED_KEY are not set, and --require is on. Set both in the environment or in the env file."
  fi
  echo "No update settings. This build has no update feature."
  exit 0
fi
[ -n "$FEED" ] || die "UPDATE_FEED_URL is missing. Set it, or unset UPDATE_PUBLIC_ED_KEY for a build with no update feature."
[ -n "$KEY" ] || die "UPDATE_PUBLIC_ED_KEY is missing. Set it, or unset UPDATE_FEED_URL for a build with no update feature."

# Feed URL check.
case "$FEED" in
  *[[:space:]\"\'\\]*) die "UPDATE_FEED_URL has a space, quote or backslash." ;;
esac
LOOPBACK=0
case "$FEED" in
  https://*) REST="${FEED#https://}" ;;
  http://*)  REST="${FEED#http://}" ;;
  *) die "UPDATE_FEED_URL must start with https://" ;;
esac
AUTH="${REST%%/*}"
HOST="${AUTH%%:*}"
[ -n "$HOST" ] || die "UPDATE_FEED_URL has no host."
case "$AUTH" in *@*) die "UPDATE_FEED_URL must not have a user name or password." ;; esac
case "$FEED" in
  http://*)
    case "$HOST" in
      localhost|127.0.0.1) LOOPBACK=1 ;;
      *) die "UPDATE_FEED_URL uses http. Use https. Only localhost and 127.0.0.1 may use http." ;;
    esac
    ;;
esac

# Key check: base64 that decodes to exactly 32 bytes.
case "$KEY" in
  *[!A-Za-z0-9+/=]*) die "UPDATE_PUBLIC_ED_KEY is not base64." ;;
esac
[ $(( ${#KEY} % 4 )) -eq 0 ] || die "UPDATE_PUBLIC_ED_KEY is not valid base64 (bad length)."
# GNU base64 uses -d. The macOS tool used -D before macOS 13. Try both.
BYTES="$(printf '%s' "$KEY" | { base64 -d 2>/dev/null || base64 -D 2>/dev/null; } | wc -c | tr -d ' ')" || BYTES=0
[ "$BYTES" = "32" ] || die "UPDATE_PUBLIC_ED_KEY decodes to $BYTES bytes. It must be 32 bytes."

[ -f "$PLIST" ] || die "Info.plist not found: $PLIST"

# set_key KEY TYPE VALUE: add or replace.
set_key() {
  local k="$1" t="$2" v="$3"
  if "$PB" -c "Print :$k" "$PLIST" >/dev/null 2>&1; then
    "$PB" -c "Set :$k $v" "$PLIST" >/dev/null
  else
    "$PB" -c "Add :$k $t $v" "$PLIST" >/dev/null
  fi
}

set_key SUFeedURL string "$FEED"
set_key SUPublicEDKey string "$KEY"
set_key SUEnableAutomaticChecks bool true
set_key SUAllowsAutomaticUpdates bool false
# An update must pass the EdDSA check before Sparkle extracts it.
set_key SUVerifyUpdateBeforeExtraction bool true
# The feed must carry an EdDSA signature. make-appcast.sh makes sure it does.
set_key SURequireSignedFeed bool true

if [ "$LOOPBACK" -eq 1 ]; then
  "$PB" -c "Print :NSAppTransportSecurity" "$PLIST" >/dev/null 2>&1 || \
    "$PB" -c "Add :NSAppTransportSecurity dict" "$PLIST" >/dev/null
  set_key NSAppTransportSecurity:NSAllowsLocalNetworking bool true
  echo "warning: the feed uses http on $HOST. This is a test build. Do not ship it." >&2
fi
echo "Update settings written to $PLIST (feed host: $HOST)."
