#!/bin/bash
# Replaces the WardAxis build in the macOS test VM: downloads and checks the new build,
# removes the previous version with its system extension and data, then installs.
# Runs inside the VM, never on the development Mac (docs/TEST-DEVICES.md).
#
# Usage: install-build.sh [URL]
#   URL           Zip made with `ditto -c -k --keepParent WardAxis.app` (default: the
#                 host on the UTM shared network, http://192.168.64.1:8765/WardAxis-Debug.zip)
#   EXPECTED_TEAM Optional environment variable; the signing team ID must match it.
#   ALLOW_PENDING Set to 1 to install although an old extension waits for a restart
#                 to uninstall. Activation can then fail until the VM restarts.
#
# Trust boundary: the zip arrives over plain HTTP from the host. The script trusts it
# only after the code signature verifies. It checks the new build before it removes
# anything, so a bad download leaves the VM as it was. It never prints the VM's
# provisioning UDID, and it deletes only paths named after the build's bundle ID.

set -euo pipefail

readonly URL="${1:-http://192.168.64.1:8765/WardAxis-Debug.zip}"
readonly APP_NAME="WardAxis.app"
readonly MAX_BYTES=$((200 * 1024 * 1024))

# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"
readonly DEST="$WARDAXIS_DEST"

require_vm
[[ "$(csrutil status)" == *enabled* ]] || fail "SIP is off; restore the clean snapshot"
pass "running in a VM with SIP on"

# MARK: - Download and check the new build

WORK="$(mktemp -d "${TMPDIR:-/tmp}/wardaxis-install.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

curl --fail --silent --show-error --location --max-filesize "$MAX_BYTES" \
    --output "$WORK/build.zip" "$URL" || fail "download from $URL"
pass "downloaded $(du -h "$WORK/build.zip" | cut -f1)"

ditto -x -k "$WORK/build.zip" "$WORK/extract" || fail "unzip"
APP="$WORK/extract/$APP_NAME"
[[ -d "$APP" ]] || fail "the zip holds no $APP_NAME at its top level"
pass "extracted"

codesign --verify --deep --strict "$APP" 2>"$WORK/codesign.err" || fail "code signature: $(head -1 "$WORK/codesign.err")"
pass "code signature verifies"

TEAM="$(codesign -dv "$APP" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}')"
[[ -n "$TEAM" && "$TEAM" != "not set" ]] || fail "the app has no signing team"
if [[ -n "${EXPECTED_TEAM:-}" && "$TEAM" != "$EXPECTED_TEAM" ]]; then
    fail "signed by team $TEAM, expected $EXPECTED_TEAM"
fi
pass "signed by team $TEAM"

APP_ID="$(bundle_id_of "$APP")"
valid_bundle_id "$APP_ID" || fail "unexpected bundle ID $APP_ID"
EXT_ID="$(defaults read "$APP/Contents/Info" WANetworkFilterBundleIdentifier)"
[[ "$EXT_ID" == "$APP_ID".* && "${EXT_ID#"$APP_ID".}" != *.* ]] || fail "extension ID $EXT_ID is not a direct child of $APP_ID"
EXT="$APP/Contents/Library/SystemExtensions/${EXT_ID}.systemextension"
[[ -d "$EXT" ]] || fail "$EXT_ID is not embedded"
EXT_TEAM="$(codesign -dv "$EXT" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}')"
[[ "$EXT_TEAM" == "$TEAM" ]] || fail "extension signed by team $EXT_TEAM, app by $TEAM"
pass "embeds $EXT_ID, same team"

PROFILE="$APP/Contents/embedded.provisionprofile"
[[ -f "$PROFILE" ]] || fail "no embedded provisioning profile"
UDID="$(system_profiler SPHardwareDataType | awk -F': ' '/Provisioning UDID/ {print $2}')"
[[ -n "$UDID" ]] || fail "cannot read the VM's provisioning UDID"
grep -qF "<string>${UDID}</string>" <<<"$(security cms -D -i "$PROFILE" 2>/dev/null)" \
    || fail "the profile does not include this VM; register it in the Developer portal and rebuild"
pass "profile includes this VM"

# MARK: - Remove the previous version

quit_app "$APP_ID"
trash_app "$APP_ID"
remove_app_data "$APP_ID"

# These need an administrator or the app's own API, so the script only reports them.
# macOS ships bash 3.2: no mapfile, and an empty array is unset under `set -u`.
provider_ids="$(provider_ids_of "$APP")"
# shellcheck disable=SC2086 # One ID per word; valid_bundle_id allows no spaces.
for provider in $(saved_configurations $provider_ids); do
    fail "a network configuration for $provider remains; delete it in System Settings > Network > Filters (or VPN), then run again"
done
has_profile "$APP_ID" && fail "a configuration profile names $APP_ID; remove it in System Settings > General > Device Management"
pass "no WardAxis network configuration or profile"

remaining="$(extension_rows "$APP_ID")"
if has_active_extension "$APP_ID"; then
    fail "an old system extension is still active; turn it off under System Settings > General > Login Items & Extensions > WardAxis Extensions, then run again"
fi
if [[ -n "$remaining" ]]; then
    if [[ "${ALLOW_PENDING:-0}" != "1" ]]; then
        printf '%s\n' "$remaining"
        fail "an old system extension uninstalls at the next restart; restart the VM and run again (or set ALLOW_PENDING=1)"
    fi
    note "an old system extension still waits for a restart to uninstall"
else
    pass "no WardAxis system extension installed"
fi

# MARK: - Install the new build

ditto "$APP" "$DEST" || fail "copy to /Applications"
codesign --verify --deep --strict "$DEST" || fail "signature broke during the copy"
pass "installed $DEST"

# For cleanup.sh: the IDs to remove once the app itself is gone.
{
    printf 'app_id=%s\n' "$APP_ID"
    for provider in $provider_ids; do printf 'provider_id=%s\n' "$provider"; done
} >"$WARDAXIS_STATE_FILE"

printf '\nSystem extension state:\n'
systemextensionsctl list 2>/dev/null | grep -F "$EXT_ID" || printf '  %s is not installed\n' "$EXT_ID"
printf '\nNext: open WardAxis → Network Filter (docs/TEST-DEVICES.md, system extension approval).\n'
