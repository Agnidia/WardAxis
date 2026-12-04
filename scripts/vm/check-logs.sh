#!/bin/bash
# Prints the recent WardAxis filter log lines and fails when one exposes more than a
# fixed error name: an OS error description, an error domain or a numeric OS code
# (ADR 0025 D5, ADR 0026 D5). Runs inside the macOS test VM; reads only.
#
# Usage: check-logs.sh [MINUTES]
#   MINUTES   How far back to read (default 30)

set -euo pipefail

readonly MINUTES="${1:-30}"
DIR="$(cd "$(dirname "$0")" && pwd)"
readonly DIR
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"
readonly APP="$WARDAXIS_DEST"

[[ "$MINUTES" =~ ^[0-9]+$ && "$MINUTES" -gt 0 ]] || fail "MINUTES must be a positive whole number"
require_vm
[[ -d "$APP" ]] || fail "$APP is not installed"
APP_ID="$(bundle_id_of "$APP")"
valid_bundle_id "$APP_ID" || fail "unexpected bundle ID $APP_ID"

lines="$(log show --last "${MINUTES}m" --info --debug --style compact \
    --predicate "subsystem BEGINSWITH \"$APP_ID\" AND category == \"filter\"" 2>/dev/null \
    | grep -v '^Timestamp' || true)"

if [[ -z "$lines" ]]; then
    printf 'note  no filter log lines in the last %s minutes\n' "$MINUTES"
    exit 0
fi
printf '%s\n' "$lines"
printf '\n%s filter lines\n' "$(wc -l <<<"$lines" | tr -d ' ')"

# A failure line ends in one fixed name, such as "failed: permissionDenied".
leaks="$(grep -E 'Error Domain=|NSLocalizedDescription|NSUnderlyingError|[Cc]ode=-?[0-9]+|failed: .*[^A-Za-z]' <<<"$lines" || true)"
if [[ -n "$leaks" ]]; then
    printf '\n%s\n' "$leaks" >&2
    fail "the lines above expose more than a fixed error name"
fi
printf 'ok    failure lines hold fixed error names only\n'
