#!/bin/bash
# Removes everything a test run left in the macOS test VM: the WardAxis app, its system
# extension, its data and preferences, and the test scripts. Run it after the last
# check (docs/TEST-DEVICES.md). Runs inside the VM.
#
# Usage: cleanup.sh [--force] [--keep-scripts]
#   --force          Go on although a network configuration still names a WardAxis
#                    extension. macOS keeps such an entry after the app is gone, so
#                    without this flag the script stops and says how to remove it.
#   --keep-scripts   Leave the test scripts in place.
#
# Exits 0 when the VM is clean, 3 when only a restart is left (an extension waits to
# uninstall; run the script again after the restart), and 1 on a failure.
#
# The IDs to remove come from the installed app or, once it is gone, from the file
# install-build.sh wrote. The script deletes only paths named after those IDs, and it
# removes the test files only once the VM is clean, so a second run can finish the job.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
readonly DIR
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"

force=0
keep_scripts=0
for arg in "$@"; do
    case "$arg" in
        --force) force=1 ;;
        --keep-scripts) keep_scripts=1 ;;
        *) sed -n '6,13p' "$0" >&2; exit 2 ;;
    esac
done

require_vm

# MARK: - Which build to remove

app_id=""
provider_ids=""
if [[ -d "$WARDAXIS_DEST" ]]; then
    app_id="$(bundle_id_of "$WARDAXIS_DEST")"
    provider_ids="$(provider_ids_of "$WARDAXIS_DEST")"
elif [[ -f "$WARDAXIS_STATE_FILE" ]]; then
    app_id="$(sed -n 's/^app_id=//p' "$WARDAXIS_STATE_FILE" | head -1)"
    provider_ids="$(sed -n 's/^provider_id=//p' "$WARDAXIS_STATE_FILE")"
fi
if [[ -z "$app_id" ]]; then
    note "no WardAxis app and no record of one; nothing of the app to remove"
else
    valid_bundle_id "$app_id" || fail "unexpected bundle ID $app_id"
    for provider in $provider_ids; do
        valid_bundle_id "$provider" || fail "unexpected extension ID $provider"
    done
    pass "removing $app_id"
fi

# MARK: - Remove the app

if [[ -n "$app_id" ]]; then
    # The app removes its filter and DNS configurations on Turn Off Network Filter and
    # Turn Off DNS Protection; once the app is gone, only System Settings can.
    # shellcheck disable=SC2086 # One ID per word; valid_bundle_id allows no spaces.
    configured="$(saved_configurations $provider_ids)"
    if [[ -n "$configured" ]]; then
        if [[ "$force" != "1" ]]; then
            printf '%s\n' "$configured"
            fail "a network configuration names the extension above; select Turn Off Network Filter or Turn Off DNS Protection in WardAxis (or delete it in System Settings > Network > Filters & Proxies), then run again, or pass --force"
        fi
        note "a network configuration remains (--force); delete it in System Settings > Network > Filters & Proxies"
    fi

    quit_app "$app_id"
    trash_app "$app_id"
    remove_app_data "$app_id"
fi

# MARK: - What is left

clean=1
restart=0

if [[ -n "$app_id" ]]; then
    # shellcheck disable=SC2086
    configured="$(saved_configurations $provider_ids)"
    if [[ -n "$configured" ]]; then
        note "network configuration left for: $(tr '\n' ' ' <<<"$configured")(System Settings > Network > Filters & Proxies)"
        clean=0
    fi
    if has_profile "$app_id"; then
        note "a configuration profile names $app_id (System Settings > General > Device Management)"
        clean=0
    fi
    # Reported, not deleted: a name match alone is not proof the path is ours.
    left="$(remaining_paths "$app_id")"
    if [[ -n "$left" ]]; then
        printf '%s\n' "$left"
        note "the paths above still carry $app_id in their name; check and delete them, then run again"
        clean=0
    else
        pass "no file or folder named after $app_id"
    fi
    rows="$(extension_rows "$app_id")"
    if has_active_extension "$app_id"; then
        printf '%s\n' "$rows"
        note "a system extension is still active; turn it off under System Settings > General > Login Items & Extensions"
        clean=0
    elif [[ -n "$rows" ]]; then
        note "a system extension uninstalls at the next restart; restart the VM, then run this script again"
        restart=1
    else
        pass "no WardAxis system extension"
    fi
fi

if [[ "$clean" != "1" ]]; then
    fail "the VM is not clean yet; fix the notes above and run again"
fi
if [[ "$restart" == "1" ]]; then
    note "kept the test scripts and $WARDAXIS_STATE_FILE for the run after the restart"
    exit 3
fi

# MARK: - Test files

rm -f "$WARDAXIS_STATE_FILE"
if [[ "$keep_scripts" != "1" ]]; then
    rm -f "$HOME/vm-scripts.zip" "$HOME/vm-install-build.sh"
    # Deleting the folder this script runs from is safe: bash keeps the open file.
    [[ "$DIR" == "$HOME/vm" ]] && rm -rf "$DIR"
    pass "removed the test scripts"
fi
# The check results run-checks.sh left for the host (run-recorded.sh); fixed path, never from input.
rm -rf "$HOME/wardaxis-checks"

pass "the VM holds no WardAxis app, extension, configuration or data"
printf '\nTerminal keeps Full Disk Access and App Management. Turn them off in System Settings > Privacy & Security if this VM is used for anything else, or restore the clean copy.\n'
