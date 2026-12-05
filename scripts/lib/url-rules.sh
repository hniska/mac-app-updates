# Shared URL rules. Source this file. Do not run it.
#
# url_problem URL: print one short reason when URL is not allowed, else print
# nothing. Rule: https, or http to localhost or 127.0.0.1 (for tests). No
# space, quote or backslash. No user name or password.
url_problem() {
  local url="$1" rest auth host
  case "$url" in
    *[[:space:]\"\'\\]*) echo "it has a space, quote or backslash"; return 0 ;;
  esac
  case "$url" in
    https://*) rest="${url#https://}" ;;
    http://*)  rest="${url#http://}" ;;
    *) echo "it must start with https://"; return 0 ;;
  esac
  auth="${rest%%[/?#]*}"
  host="${auth%%:*}"
  [ -n "$host" ] || { echo "it has no host"; return 0; }
  case "$auth" in *@*) echo "it has a user name or password"; return 0 ;; esac
  case "$url" in
    http://*)
      case "$host" in
        localhost|127.0.0.1) ;;
        *) echo "it uses http. Use https. Only localhost and 127.0.0.1 may use http"; return 0 ;;
      esac
      ;;
  esac
  return 0
}
