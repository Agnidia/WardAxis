#!/bin/bash
# Replaces the WardAxis build in the macOS test VM: downloads and checks the new build,
# removes the previous version with its system extension and data, then installs.
# Runs inside the VM, never on the development Mac (docs/TEST-DEVICES.md).
#
# Usage: vm-install-build.sh [URL]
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
readonly DEST="/Applications/${APP_NAME}"
readonly MAX_BYTES=$((200 * 1024 * 1024))

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
pass() { printf 'ok    %s\n' "$1"; }
note() { printf 'note  %s\n' "$1"; }

[[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" == "1" ]] || fail "not a VM; test system extensions only in the test VM"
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

APP_ID="$(defaults read "$APP/Contents/Info" CFBundleIdentifier)"
# The ID decides what the cleanup deletes, so it must look like a reverse-DNS ID.
[[ "$APP_ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || fail "unexpected bundle ID $APP_ID"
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

extension_rows() {
    systemextensionsctl list 2>/dev/null | grep -F "$APP_ID." || true
}

if pgrep -xq WardAxis; then
    osascript -e 'tell application id "'"$APP_ID"'" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5; do pgrep -xq WardAxis || break; sleep 1; done
    pgrep -xq WardAxis && fail "WardAxis is still running; quit it and run again"
    pass "quit the running copy"
fi

if [[ -d "$DEST" ]]; then
    # Only a move to the Trash by Finder makes macOS remove the app's system
    # extensions; `rm` would leave them active.
    osascript -e "tell application \"Finder\" to delete (POSIX file \"$DEST\" as alias)" >/dev/null \
        || fail "Finder could not move $DEST to the Trash; allow Terminal to control Finder and run again"
    pass "moved the previous app to the Trash"
    for _ in $(seq 1 15); do
        grep -qE "activated (enabled|waiting for user)" <<<"$(extension_rows)" || break
        sleep 1
    done
    for trashed in "$HOME"/.Trash/WardAxis*.app; do
        [[ -d "$trashed" ]] || continue
        [[ "$(defaults read "$trashed/Contents/Info" CFBundleIdentifier 2>/dev/null)" == "$APP_ID" ]] || continue
        rm -rf "$trashed"
    done
    pass "emptied the previous app from the Trash"
fi

# Sandboxed app and extension data, group containers, saved window state and preferences.
shopt -s nullglob
leftovers=(
    "$HOME/Library/Containers/$APP_ID" "$HOME/Library/Containers/$APP_ID".*
    "$HOME/Library/Group Containers/"*".$APP_ID" "$HOME/Library/Group Containers/"*".$APP_ID".*
    "$HOME/Library/Application Scripts/$APP_ID" "$HOME/Library/Application Scripts/$APP_ID".*
    "$HOME/Library/Saved Application State/$APP_ID.savedState"
    "$HOME/Library/Preferences/$APP_ID.plist"
    "$HOME/Library/Caches/$APP_ID"
)
shopt -u nullglob
removed=0
for path in "${leftovers[@]}"; do
    [[ -e "$path" ]] || continue
    rm -rf "$path" 2>/dev/null \
        || fail "cannot delete $path; allow Terminal in the macOS prompt (or System Settings > Privacy & Security > App Management), then run again"
    removed=$((removed + 1))
done
# cfprefsd caches preferences; without a restart it can write the deleted values back.
killall -u "$USER" cfprefsd 2>/dev/null || true
pass "removed app data and preferences ($removed paths)"

# These need an administrator or the app's own API, so the script only reports them.
if grep -qF "$APP_ID" <<<"$(plutil -p /Library/Preferences/com.apple.networkextension.plist 2>/dev/null)"; then
    fail "a WardAxis network configuration remains; delete it in System Settings > Network > Filters, then run again"
fi
if grep -qiF "$APP_ID" <<<"$(profiles list 2>/dev/null)"; then
    fail "a configuration profile names $APP_ID; remove it in System Settings > General > Device Management"
fi
pass "no WardAxis network configuration or profile"

remaining="$(extension_rows)"
if grep -qE "activated (enabled|waiting for user)" <<<"$remaining"; then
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

printf '\nSystem extension state:\n'
systemextensionsctl list 2>/dev/null | grep -F "$EXT_ID" || printf '  %s is not installed\n' "$EXT_ID"
printf '\nNext: open WardAxis → Network Filter (docs/TEST-DEVICES.md, system extension approval).\n'
