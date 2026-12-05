#!/bin/bash
# Reports the WardAxis state in the macOS test VM and, with expectations, checks it.
# Runs inside the VM (docs/TEST-DEVICES.md); reads only, changes nothing.
#
# Usage: check-state.sh [--extension enabled|waiting|disabled|none] [--filter present|none]
#   --extension   Expected NetworkFilter row in `systemextensionsctl list`:
#                 enabled ([activated enabled]), waiting ([activated waiting for user]),
#                 disabled ([activated disabled], its switch turned off in System Settings)
#                 or none (no active row; a row waiting to uninstall counts as none).
#   --filter      Expected filter configuration that names the NetworkFilter extension
#                 in the network preferences. On or off is shown only in System Settings
#                 and the app: the preferences file is an archive the script does not decode.
# Exits 1 when an expectation fails.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
readonly DIR
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"
readonly APP="$WARDAXIS_DEST"

usage() { sed -n '5,14p' "$0" >&2; exit 2; }

expect_extension=""
expect_filter=""
while (($#)); do
    case "$1" in
        --extension) expect_extension="${2:-}"; shift 2 || usage ;;
        --filter) expect_filter="${2:-}"; shift 2 || usage ;;
        *) usage ;;
    esac
done
case "$expect_extension" in ""|enabled|waiting|disabled|none) ;; *) usage ;; esac
case "$expect_filter" in ""|present|none) ;; *) usage ;; esac

require_vm
[[ -d "$APP" ]] || fail "$APP is not installed; run install-build.sh"

EXT_ID="$(defaults read "$APP/Contents/Info" WANetworkFilterBundleIdentifier)"
valid_bundle_id "$EXT_ID" || fail "unexpected extension ID $EXT_ID"

# MARK: - Report

row="$(systemextensionsctl list 2>/dev/null | grep -F "$EXT_ID" | tail -1 || true)"
extension_state="none"
case "$row" in
    *"[activated enabled]"*) extension_state="enabled" ;;
    *"[activated waiting for user]"*) extension_state="waiting" ;;
    *"[activated disabled]"*) extension_state="disabled" ;;
esac

filter_state="none"
[[ -n "$(saved_configurations "$EXT_ID")" ]] && filter_state="present"

pid="$(pgrep -x WardAxis | head -1 || true)"

printf 'app        %s (%s)\n' "$APP" "$(defaults read "$APP/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo '?')"
printf 'extension  %s%s\n' "$extension_state" "${row:+  [${row##*\[}}"
printf 'filter     %s\n' "$filter_state"
if [[ -n "$pid" ]]; then
    printf 'process    running, %s%% CPU\n' "$(ps -o %cpu= -p "$pid" | tr -d ' ')"
else
    printf 'process    not running\n'
fi

# MARK: - Check

if [[ -n "$expect_extension" && "$extension_state" != "$expect_extension" ]]; then
    fail "extension is $extension_state, expected $expect_extension"
fi
if [[ -n "$expect_filter" && "$filter_state" != "$expect_filter" ]]; then
    fail "filter configuration is $filter_state, expected $expect_filter"
fi
if [[ -n "$expect_extension$expect_filter" ]]; then
    printf 'ok    state matches\n'
fi
