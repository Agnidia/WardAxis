#!/bin/bash
# Prints the recent WardAxis filter and DNS log lines and fails when one exposes more than
# a fixed error name: an OS error description, an error domain or a numeric OS code
# (ADR 0025 D5, ADR 0026 D5), or, in a DNS line, a looked-up name or an address
# (ADR 0032 D5), or, in the DNS proxy's stop summary, a policy apply count that no honest run
# reaches (ADR 0033 D6). Runs inside the macOS test VM; reads only.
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
    --predicate "subsystem BEGINSWITH \"$APP_ID\" AND (category == \"filter\" OR category == \"dns\")" 2>/dev/null \
    | grep -v '^Timestamp' || true)"

if [[ -z "$lines" ]]; then
    printf 'note  no filter or DNS log lines in the last %s minutes\n' "$MINUTES"
    exit 0
fi
printf '%s\n' "$lines"
printf '\n%s filter and DNS lines\n' "$(wc -l <<<"$lines" | tr -d ' ')"

# A failure line ends in one fixed name, such as "failed: permissionDenied".
leaks="$(grep -E 'Error Domain=|NSLocalizedDescription|NSUnderlyingError|[Cc]ode=-?[0-9]+|failed: .*[^A-Za-z]' <<<"$lines" || true)"
if [[ -n "$leaks" ]]; then
    printf '\n%s\n' "$leaks" >&2
    fail "the lines above expose more than a fixed error name"
fi
printf 'ok    failure lines hold fixed error names only\n'

# The VM checks look up example.com and the denied demo name; a DNS line must never carry either or any address.
# Only the message text after the [subsystem:dns] tag and the console prefix (level glyphs,
# "[WardAxis] [19:37:37.970] "): either timestamp would match the IPv6 pattern.
dns_leaks="$(sed -n '/:dns\] /{s/^.*:dns\] //; s/^[^[]*\[[^]]*\] \[[0-9:.]*\] //; p;}' <<<"$lines" | grep -Ei 'example\.com|wardaxis\.test|([0-9]{1,3}\.){3}[0-9]{1,3}|[0-9a-f]{1,4}(:[0-9a-f]{0,4}){2,}' || true)"
if [[ -n "$dns_leaks" ]]; then
    printf '\n%s\n' "$dns_leaks" >&2
    fail "the DNS lines above expose a name or an address"
fi
printf 'ok    DNS lines hold no name or address\n'

# The stop summary counts the calls to apply a policy document during the session. A few follow the
# app's saves and its retries; a count that grows with time is a loop of the app or the provider.
readonly MAXIMUM_APPLIES=20
# The console prefix (level mark, tag, time) sits between the category and the message.
summary="$(sed -n 's/^.*:dns\].* DNS proxy stopped: //p' <<<"$lines" | tail -1)"
if [[ -z "$summary" ]]; then
    printf 'note  no DNS proxy stop summary in the last %s minutes, policy apply count not checked\n' "$MINUTES"
else
    applies="$(sed -n 's/.*[[:space:]]applies=\([0-9]*\).*/\1/p' <<<" $summary" | head -1)"
    [[ -n "$applies" ]] || fail "the DNS proxy stop summary has no applies counter"
    ((applies <= MAXIMUM_APPLIES)) || fail "the DNS proxy took $applies policy applies (more than $MAXIMUM_APPLIES): an apply loop"
    printf 'ok    DNS proxy policy applies bounded (%s)\n' "$applies"
fi
