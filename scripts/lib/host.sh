#!/bin/bash
# Shared steps of the scripts that run on the development Mac and record a run: the device checks
# and the recorded VM run. Sourced, never run. Not copied into the VM.

die() {
    printf 'FAIL: %s\n' "$1" >&2
    exit "${2:-2}"
}

# Stops the screen recording whose pid is in rec_pid and clears it. An interrupt first, so the
# recorder can finish its file; a kill only when it does not end within about 30 s.
stop_recording() {
    [[ -n "$rec_pid" ]] || return 0
    if kill -0 "$rec_pid" 2>/dev/null; then
        kill -INT "$rec_pid" 2>/dev/null || true
        for _ in $(seq 1 60); do
            kill -0 "$rec_pid" 2>/dev/null || break
            sleep 0.5
        done
        if kill -0 "$rec_pid" 2>/dev/null; then
            kill -TERM "$rec_pid" 2>/dev/null || true
            sleep 1
            kill -KILL "$rec_pid" 2>/dev/null || true
        fi
    fi
    wait "$rec_pid" 2>/dev/null || true
    rec_pid=""
}

# The Keychain item of this Mac with the password of the VM test account. A name, not the password.
# shellcheck disable=SC2034 # Read by vm-operator.sh and preflight.sh.
readonly VM_PASSWORD_SERVICE="wardaxis-vm-test"

# The UTM window of the test VM.
# shellcheck disable=SC2034 # Read by the scripts that source this file.
readonly UTM_APP="com.utmapp.UTM" VM_WINDOW="macOS"

# vm_window: ID, width and height in points of that window, or nothing when it is not on screen.
vm_window() {
    { orca computer list-windows --app "$UTM_APP" 2>/dev/null || true; } \
        | sed -nE 's/.*id:([0-9]{1,10}) "'"$VM_WINDOW"'" \(([0-9]{2,5})x([0-9]{2,5}) @.*/\1 \2 \3/p' | sed -n 1p
}

# Settings of the URL filter build, ignored by git.
readonly LOCAL_XCCONFIG="$ROOT/Configurations/local.xcconfig"

# The port that Server/compose.yaml publishes the PIR server on.
# shellcheck disable=SC2034 # Read by the scripts that source this file.
readonly PIR_PORT="8081"

port_in_use() { lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }

# port_owner PORT: name and process ID of what listens there.
port_owner() { lsof -nP -iTCP:"$1" -sTCP:LISTEN -Fcp 2>/dev/null | awk '/^p/ { id = substr($0, 2) } /^c/ { print substr($0, 2) " (process " id ")"; exit }'; }

# lan_address: the IPv4 address of this Mac on the network of its default route, or nothing.
lan_address() {
    local interface
    interface="$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')"
    [[ -z "$interface" ]] || ipconfig getifaddr "$interface" 2>/dev/null || true
}

# build_tool SOURCE OUTPUT LOG: compiles a helper when the output is missing or older than the
# source, and signs it ad hoc. The compiler output goes to LOG.
build_tool() {
    [[ -f "$1" ]] || return 1
    if [[ ! -x "$2" || "$1" -nt "$2" ]]; then
        swiftc -O -target arm64-apple-macos26 "$1" -o "$2" >"$3" 2>&1 \
            && codesign -s - -f "$2" >>"$3" 2>&1
    fi
}

# The check groups per platform, in the order they run. changed-checks.sh selects from them;
# run-checks.sh in the VM keeps its own list, because this file is not copied there.
# shellcheck disable=SC2034 # Constants for the scripts that source this file.
{
    readonly VM_ALL="network-filter dns safari"
    readonly DEVICE_ALL="tour url-filter dns-tunnel safari"
    readonly TVOS_ALL="tour dns-tunnel"
}

# resolve_suite SUITE PLATFORM ALL: sets GROUPS_RUN (space separated, in the order of ALL) and
# GROUPS_WHY (one line per file) for `changed`, `all` or a comma-separated list of names of ALL.
# With nothing to run, prints the reason and exits 3, which is not a pass.
GROUPS_RUN=""
GROUPS_WHY=""
resolve_suite() {
    local suite="$1" platform="$2" all="$3" wanted="" group lines=""
    case "$suite" in
        all) wanted="$all" ;;
        changed)
            lines="$("$ROOT/scripts/lib/changed-checks.sh" "$platform")" || die "the changed files could not be read"
            wanted="$(awk -F'\t' '$1 == "run" { print $2 }' <<<"$lines" | sort -u | tr '\n' ' ')"
            GROUPS_WHY="$(awk -F'\t' '$1 == "run" { print $2 ": " $3 } $1 == "none" { print "no check on this platform: " $2 }' <<<"$lines")"
            ;;
        *)
            [[ "$suite" =~ ^[a-z-]+(,[a-z-]+)*$ ]] || die "--suite must be changed, all or names from: $all"
            wanted="${suite//,/ }"
            for group in $wanted; do
                case " $all " in *" $group "*) ;; *) die "--suite: $group is not one of: $all" ;; esac
            done
            ;;
    esac
    for group in $all; do
        case " $wanted " in *" $group "*) GROUPS_RUN="${GROUPS_RUN:+$GROUPS_RUN }$group" ;; esac
    done
    if [[ -z "$GROUPS_RUN" ]]; then
        [[ -z "$GROUPS_WHY" ]] || printf '%s\n' "$GROUPS_WHY"
        printf 'NOTHING TO TEST: no uncommitted file belongs to a check of this platform. Use --suite all for the full check.\n'
        exit 3
    fi
}

# Sets pir_build_settings for a build whose URL filter needs no PIR server, as for the Safari rules:
# the app refuses to turn the filter on, and so stores no policy, while the address or token is empty
# (ADR 0038 D4). Without local.xcconfig, a loopback address where nothing listens and a random token
# stand in, so the filter can never reach a server. With local.xcconfig, its values stay.
# shellcheck disable=SC2034 # Read by the scripts that source this file.
pir_build_settings=()
# shellcheck disable=SC2034
use_placeholder_pir() {
    [[ ! -f "$LOCAL_XCCONFIG" ]] || return 0
    pir_build_settings=("URL_FILTER_PIR_SERVER_URL=http://127.0.0.1:9" "URL_FILTER_PIR_TOKEN=$(openssl rand -hex 24)")
}
