#!/bin/bash
# Writes one text file with what a WardAxis test run needs for a bug report: OS build,
# app version and signature, extension rows, saved network configurations and the
# recent WardAxis and system extension log. Runs inside the macOS test VM; reads only.
#
# Usage: collect-report.sh [MINUTES]
#   MINUTES   How far back to read the log (default 30)
# Writes ~/Desktop/wardaxis-report-<date>.txt and prints its path.
#
# Leaves out the provisioning UDID, the hardware serial and private log values: the
# report may be attached to an issue.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
readonly DIR
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"

readonly MINUTES="${1:-30}"
[[ "$MINUTES" =~ ^[0-9]+$ && "$MINUTES" -gt 0 ]] || fail "MINUTES must be a positive whole number"
require_vm

report="$HOME/Desktop/wardaxis-report-$(date '+%Y%m%d-%H%M%S').txt"
app_id=""
[[ -d "$WARDAXIS_DEST" ]] && app_id="$(bundle_id_of "$WARDAXIS_DEST")"
[[ -z "$app_id" ]] || valid_bundle_id "$app_id" || fail "unexpected bundle ID $app_id"

section() { printf '\n== %s ==\n' "$1"; }

{
    printf 'WardAxis VM report, %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"

    section "System"
    sw_vers
    printf 'SIP: %s\n' "$(csrutil status 2>/dev/null)"

    section "App"
    if [[ -n "$app_id" ]]; then
        printf '%s %s (%s)\n' "$app_id" \
            "$(defaults read "$WARDAXIS_DEST/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo '?')" \
            "$(defaults read "$WARDAXIS_DEST/Contents/Info" CFBundleVersion 2>/dev/null || echo '?')"
        codesign -dv "$WARDAXIS_DEST" 2>&1 | grep -E '^(Identifier|TeamIdentifier|Timestamp|Runtime Version)=' || true
        if codesign --verify --deep --strict "$WARDAXIS_DEST" 2>/dev/null; then
            echo "signature: verifies"
        else
            echo "signature: FAILS"
        fi
        pgrep -xq WardAxis && printf 'running, %s%% CPU\n' "$(ps -o %cpu= -p "$(pgrep -x WardAxis | head -1)" | tr -d ' ')"
    else
        echo "not installed"
    fi

    section "System extensions"
    if [[ -n "$app_id" ]]; then
        rows="$(extension_rows "$app_id")"
        printf '%s\n' "${rows:-none}"
    fi

    section "Saved network configurations"
    if [[ -n "$app_id" ]]; then
        # shellcheck disable=SC2046 # One ID per word; valid_bundle_id allows no spaces.
        configured="$(saved_configurations $(provider_ids_of "$WARDAXIS_DEST"))"
        printf '%s\n' "${configured:-none}"
    fi

    section "Log, last $MINUTES minutes"
    if [[ -n "$app_id" ]]; then
        log show --last "${MINUTES}m" --info --style compact \
            --predicate "subsystem BEGINSWITH \"$app_id\" OR (subsystem == \"com.apple.sx\" AND eventMessage CONTAINS \"$app_id\")" \
            2>/dev/null | grep -v '^Timestamp' | tail -500 || true
    fi
} >"$report"

printf '%s\n' "$report"
