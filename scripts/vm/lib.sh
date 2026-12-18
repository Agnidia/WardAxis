#!/bin/bash
# Shared steps of the VM scripts in this folder. Sourced, never run.
#
# Every function that deletes takes the bundle ID from a value the caller validated
# with valid_bundle_id, and deletes only paths named after it.

# shellcheck disable=SC2034 # Constants for the scripts that source this file.
# Written by install-build.sh, read by cleanup.sh: which build the VM holds.
readonly WARDAXIS_STATE_FILE="$HOME/.wardaxis-vm-test"
readonly WARDAXIS_DEST="/Applications/WardAxis.app"
readonly NE_PREFS="/Library/Preferences/com.apple.networkextension.plist"
# The development Mac as the VM sees it on the UTM shared network, the port
# serve-build.sh serves the build on, and the Mac's key for ssh into the VM.
readonly UTM_HOST="192.168.64.1"
readonly SERVE_PORT="8765"
readonly VM_KEY="$HOME/.ssh/wardaxis-vm_ed25519"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
pass() { printf 'ok    %s\n' "$1"; }
note() { printf 'note  %s\n' "$1"; }

# Waits up to 10 s for WardAxis to quit, so the next launch is a fresh process.
wait_for_app_exit() {
    for _ in {1..20}; do pgrep -x WardAxis >/dev/null || break; sleep 0.5; done
}

require_vm() {
    [[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" == "1" ]] \
        || fail "not a VM; test system extensions only in the test VM"
}

# For the scripts that drive the VM from outside it.
require_host() {
    [[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != "1" ]] \
        || fail "run this on the development Mac, not in the VM"
}

# $2 must be a whole number above zero; $1 names it in the failure.
require_positive_int() {
    [[ "$2" =~ ^[0-9]+$ && "$2" -gt 0 ]] || fail "$1 must be a positive whole number"
}

# The team in a bundle's signature; empty when it is unsigned or ad hoc.
team_of() {
    codesign -dv "$1" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}'
}

# An ID decides what gets deleted, so it must look like a reverse-DNS ID.
valid_bundle_id() {
    [[ "$1" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]
}

bundle_id_of() {
    defaults read "$1/Contents/Info" CFBundleIdentifier 2>/dev/null
}

# The IDs a network configuration can name as its provider: the app's system
# extensions, app extensions and ExtensionKit extensions (the URL filter). Not the app's
# own ID, which macOS also keeps in per-app path rules.
provider_ids_of() {
    local bundle id
    for bundle in "$1"/Contents/Library/SystemExtensions/*.systemextension \
        "$1"/Contents/PlugIns/*.appex "$1"/Contents/Extensions/*.appex; do
        [[ -d "$bundle" ]] || continue
        id="$(bundle_id_of "$bundle")"
        valid_bundle_id "$id" && printf '%s\n' "$id"
    done
}

# Prints each provider ID that a saved network configuration names.
saved_configurations() {
    local prefs provider
    prefs="$(plutil -p "$NE_PREFS" 2>/dev/null || true)"
    for provider in "$@"; do
        grep -qF "\"$provider\"" <<<"$prefs" && printf '%s\n' "$provider"
    done
    return 0
}

extension_rows() {
    systemextensionsctl list 2>/dev/null | grep -F "$1." || true
}

has_active_extension() {
    grep -qE "activated (enabled|waiting for user)" <<<"$(extension_rows "$1")"
}

quit_app() {
    local app_id="$1"
    pgrep -xq WardAxis || return 0
    osascript -e 'tell application id "'"$app_id"'" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5; do pgrep -xq WardAxis || break; sleep 1; done
    pgrep -xq WardAxis && fail "WardAxis is still running; quit it and run again"
    pass "quit the running copy"
}

# Only a move to the Trash by Finder makes macOS remove the app's system extensions;
# `rm` would leave them active.
trash_app() {
    local app_id="$1" trashed
    [[ -d "$WARDAXIS_DEST" ]] || return 0
    osascript -e "tell application \"Finder\" to delete (POSIX file \"$WARDAXIS_DEST\" as alias)" >/dev/null \
        || fail "Finder could not move $WARDAXIS_DEST to the Trash; allow Terminal to control Finder and run again"
    pass "moved $WARDAXIS_DEST to the Trash"
    for _ in $(seq 1 15); do
        has_active_extension "$app_id" || break
        sleep 1
    done
    for trashed in "$HOME"/.Trash/WardAxis*.app; do
        [[ -d "$trashed" ]] || continue
        [[ "$(bundle_id_of "$trashed")" == "$app_id" ]] || continue
        rm -rf "$trashed"
    done
    pass "emptied it from the Trash"
}

# Sandboxed app and extension data, group containers, saved window state and preferences.
remove_app_data() {
    local app_id="$1" path removed=0
    shopt -s nullglob
    local leftovers=(
        "$HOME/Library/Containers/$app_id" "$HOME/Library/Containers/$app_id".*
        "$HOME/Library/Group Containers/"*".$app_id" "$HOME/Library/Group Containers/"*".$app_id".*
        "$HOME/Library/Application Scripts/$app_id" "$HOME/Library/Application Scripts/$app_id".*
        "$HOME/Library/Application Scripts/"*".$app_id" "$HOME/Library/Application Scripts/"*".$app_id".*
        "$HOME/Library/Saved Application State/$app_id.savedState"
        "$HOME/Library/Preferences/$app_id.plist" "$HOME/Library/Preferences/$app_id".*.plist
        "$HOME/Library/Caches/$app_id"
        "$HOME/Library/HTTPStorages/$app_id"
    )
    shopt -u nullglob
    for path in "${leftovers[@]}"; do
        [[ -e "$path" ]] || continue
        rm -rf "$path" 2>/dev/null \
            || fail "cannot delete $path; macOS protects another app's data: turn on Terminal under System Settings > Privacy & Security > Full Disk Access, quit and reopen Terminal, then run again"
        removed=$((removed + 1))
    done
    # cfprefsd caches preferences; without a restart it can write the deleted values back.
    killall -u "$USER" cfprefsd 2>/dev/null || true
    pass "removed app data and preferences ($removed paths)"
}

# Prints every path that still carries the bundle ID in its name, so a folder the
# removal list does not know (such as a new team-prefixed one) is reported, not missed.
# Spotlight finds them anywhere but can lag or keep stale entries, so each hit must
# exist; the ~/Library walk covers what Spotlight has not indexed yet. macOS keeps its
# own copy of an extension under /Library/SystemExtensions until the uninstall ends;
# the extension check reports that state, so it is not a leftover here.
remaining_paths() {
    local app_id="$1" path
    {
        mdfind -name "$app_id" 2>/dev/null || true
        find "$HOME/Library" -maxdepth 2 -name "*$app_id*" 2>/dev/null || true
    } | sort -u | while IFS= read -r path; do
        [[ "$path" == /Library/SystemExtensions/* ]] && continue
        [[ -e "$path" ]] && printf '%s\n' "$path"
    done
    return 0
}

has_profile() {
    grep -qiF "$1" <<<"$(profiles list 2>/dev/null)"
}
