#!/bin/bash
# Checks everything a VM or device run needs and prints one list of what a person must do first, so
# a run does not stop half way (ADR 0039 D7). Changes nothing. Runs on the development Mac.
# Bash 3.2 compatible.
#
# Usage: preflight.sh vm [--auto]
#        preflight.sh device UDID [SUITE[,SUITE...]]
#        preflight.sh mac
#   vm       The macOS test VM; with --auto also what vm-operator.sh needs.
#   device   A paired iPhone, iPad or Apple TV; SUITE as in device-check.sh.
#   mac      The macOS UI tests of the WardAxis scheme.
#
# Output: `ok`, `note` and `TODO` lines. Exit: 0 ready; 1 at least one TODO; 2 bad input.
#
# Trust boundary: reads system state only. It never prints a password, a token, an address or a
# UDID; for the VM password it checks only that the Keychain item exists.

set -euo pipefail

ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
readonly ROOT
# shellcheck source-path=SCRIPTDIR source=lib/host.sh
source "$ROOT/scripts/lib/host.sh"
# shellcheck source-path=SCRIPTDIR source=vm/lib.sh
source "$ROOT/scripts/vm/lib.sh"

todos=0
todo() {
    printf 'TODO  %s\n' "$1"
    todos=$((todos + 1))
}
usage() {
    sed -n '7,12p' "$0" >&2
    exit 2
}

check_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null || todo "install $tool, or add it to PATH"
    done
}

check_vm() {
    local auto="$1" bundle port
    check_tools swiftc screencapture python3 nc
    # A locked screen or a missing permission also hides the window, so name the likely causes in order.
    bundle="$(defaults read "$UTM_APP" Registry 2>/dev/null | sed -nE 's/^ *Path = "?(\/[^"]*\.utm)"?;$/\1/p' | head -n 1 || true)"
    if [[ -n "$bundle" && ! -e "$bundle" ]]; then
        todo "attach the disk that holds the VM (UTM expects ${bundle})"
        return
    fi
    if ! "$ROOT/scripts/vm/vm-ssh.sh" run true >/dev/null 2>&1; then
        todo "start the VM in UTM and log in; if it runs, set up ssh once (docs/TEST-DEVICES.md)"
        return
    fi
    pass "the VM answers over ssh"
    for port in "$SERVE_PORT" 1080; do
        if port_in_use "$port"; then
            if [[ "$port" == "$SERVE_PORT" ]] && curl -fsS -m 3 -o /dev/null "http://$UTM_HOST:$port/i" 2>/dev/null; then
                # An unattended run would report on whatever that server built, perhaps days ago.
                if $auto; then
                    todo "stop the serve-build.sh that already runs, so the run builds the current code: $(port_owner "$port")"
                else
                    note "a serve-build.sh already runs; the run uses its build, which can be an old one"
                fi
                break
            fi
            todo "free port $port; it is used by: $(port_owner "$port")"
        fi
    done
    $auto || return 0
    check_tools orca
    if [[ -n "$(vm_window)" ]]; then
        pass "the VM window is on screen"
    else
        todo "bring the VM window titled macOS on screen, and unlock this Mac"
    fi
    if ! "$ROOT/scripts/vm/vm-ssh.sh" run test -x vm/wardaxis-ax >/dev/null 2>&1; then
        note "the VM has no scripts yet, so Accessibility is checked when the run starts"
    elif "$ROOT/scripts/vm/vm-ssh.sh" run vm/wardaxis-ax check >/dev/null 2>&1; then
        pass "ssh sessions in the VM may use Accessibility"
    else
        todo "allow Accessibility for ssh sessions in the VM (scripts/vm/enable-ssh.sh prints how)"
    fi
    if security find-generic-password -s "$VM_PASSWORD_SERVICE" >/dev/null 2>&1; then
        pass "the VM password is in the Keychain"
    else
        todo "store the password of the VM test account once: security add-generic-password -s $VM_PASSWORD_SERVICE -a test -w (it asks for the password)"
    fi
}

check_device() {
    local device="$1" suites="$2" scratch state
    check_tools xcrun xcodebuild python3
    scratch="$(mktemp -d)"
    # shellcheck disable=SC2064 # The path is fixed now.
    trap "rm -rf -- '$scratch'" EXIT
    if ! xcrun devicectl device info details --device "$device" >/dev/null 2>&1; then
        todo "connect the device to this Mac, or bring it onto the same Wi-Fi, and unlock it"
        return
    fi
    pass "the device answers"
    if xcrun devicectl device info lockState --device "$device" --json-output "$scratch/lock.json" >/dev/null 2>&1; then
        # Only the one flag leaves the file, which also names the device.
        state="$(python3 -I -c '
import json, sys
with open(sys.argv[1], "rb") as handle:
    result = json.loads(handle.read(1_000_000)).get("result", {})
print({True: "locked", False: "unlocked"}.get(result.get("passcodeRequired"), "unknown"))' "$scratch/lock.json" 2>/dev/null || true)"
        case "$state" in
            unlocked) pass "the device is unlocked; keep Auto-Lock at Never for the run" ;;
            locked) todo "unlock the device and keep it awake (Settings, Display & Brightness, Auto-Lock)" ;;
            *) note "the lock state is unknown; unlock the device" ;;
        esac
    else
        note "this device does not report a lock state"
    fi
    case ",$suites," in
        *,url-filter,*)
            check_tools docker openssl
            if ! docker info >/dev/null 2>&1; then
                todo "start Docker (the PIR server of the url-filter suite runs in it)"
            else
                pass "Docker runs"
            fi
            ! port_in_use "$PIR_PORT" || todo "free port $PIR_PORT; it is used by: $(port_owner "$PIR_PORT")"
            [[ -n "$(lan_address)" ]] || todo "connect this Mac to the network of the device"
            note "url-filter turns the WardAxis extension off in Safari's settings, and asks for the passcode at the first approval"
            ;;
    esac
    case ",$suites," in
        *,safari,*) note "safari turns the WardAxis extension on in Safari's settings; turn Safari's iCloud sync off, which can undo it" ;;
    esac
}

check_mac() {
    case "$(automationmodetool 2>/dev/null || true)" in
        *"does not require user authentication"*) pass "UI automation needs no password" ;;
        *) todo "stay at this Mac: macOS asks for your password when the UI tests start" ;;
    esac
}

require_host
case "${1:-}" in
    vm)
        case "${2:-}" in
            "") check_vm false ;;
            --auto) check_vm true ;;
            *) usage ;;
        esac
        ;;
    device)
        [[ "${2:-}" =~ ^[0-9A-Fa-f-]{8,64}$ && "${3:-}" =~ ^[a-z,-]*$ ]] || usage
        check_device "$2" "${3:-}"
        ;;
    mac) check_mac ;;
    *) usage ;;
esac
((todos == 0)) || {
    printf '%s step(s) for a person before the run.\n' "$todos"
    exit 1
}
