#!/bin/sh
# Starts PIRService (ADR 0038 D5). The token and the use case come from the environment, so the
# image carries neither. The token is never printed.
set -eu
umask 077

readonly PORT=8081
readonly CONFIG_DIR="${PIR_CONFIG_DIR:-/tmp}"

fail() {
    echo "pir: $1" >&2
    exit 64
}

[ -n "${PIR_AUTH_TOKEN:-}" ] || fail "PIR_AUTH_TOKEN is empty; refusing to start"
[ -n "${PIR_USE_CASE:-}" ] || fail "PIR_USE_CASE is empty; refusing to start"

# The values go into JSON as written, so only characters that need no escape are accepted. The
# token is the only gate to the token issuer, so a short one is refused too. The app applies the
# same rule (URLFilterPIRSettings): 16 to 512 characters from A-Z a-z 0-9 . _ ~ + / = -
case "$PIR_AUTH_TOKEN" in
    *[!A-Za-z0-9._~+/=-]*) fail "PIR_AUTH_TOKEN holds a character outside A-Z a-z 0-9 . _ ~ + / = -" ;;
esac
[ "${#PIR_AUTH_TOKEN}" -ge 16 ] || fail "PIR_AUTH_TOKEN is shorter than 16 characters"
[ "${#PIR_AUTH_TOKEN}" -le 512 ] || fail "PIR_AUTH_TOKEN is longer than 512 characters"
case "$PIR_USE_CASE" in
    *[!A-Za-z0-9._-]*) fail "PIR_USE_CASE holds a character outside A-Z a-z 0-9 . _ -" ;;
esac

set -- /pir/url-*.bin
[ -e "$1" ] || fail "no processed database in the image"
shard_count=$#

config="$CONFIG_DIR/service-config.json"
cat > "$config" <<JSON
{
  "tokens": ["$PIR_AUTH_TOKEN"],
  "usecases": [
    {
      "fileStem": "url",
      "shardCount": $shard_count,
      "name": "$PIR_USE_CASE"
    }
  ]
}
JSON
chmod 0600 "$config"

# The service reads the token from the config file, so it never needs it in its environment, where
# /proc/<pid>/environ and a crash report would show it.
unset PIR_AUTH_TOKEN
exec /pir/bin/PIRService --hostname 0.0.0.0 --port "$PORT" "$config"
