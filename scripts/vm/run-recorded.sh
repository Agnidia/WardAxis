#!/bin/bash
# Runs the macOS VM checks (run-checks.sh) from the development Mac with the VM window
# recorded and one screenshot per CHECKPOINT line, then compares the screenshots with the
# accepted baseline and writes a report (docs/TEST-DEVICES.md, ADR 0039).
# Runs on the Mac, never in the VM. serve-build.sh must already run (--build); vm-ssh.sh
# must reach the VM. The Mac terminal needs the Screen Recording permission: without it
# the window title is hidden and the recording stays empty.
#
# This script answers no prompt. It prints the VM output as it arrives; the operator
# answers with `vm-ssh.sh send [TEXT]` and takes System Settings, macOS prompts and the VM
# test account password as Test on the VM in AGENTS.md says. A screenshot is taken when
# the script reads a CHECKPOINT line, up to 2 s after the step outcome, so a prompt the
# operator answers at once can already be gone from the picture.
#
# Usage: run-recorded.sh [--from N] [--accept [--force-accept]] [--allow-display-recording]
#   --from N    Resume run-checks.sh at step N (scripts already in the VM home folder).
#   --accept    Make this run's screenshots the new baseline. compare-screens refuses while
#               a checkpoint fails or is missing.
#   --force-accept
#               With --accept, take the baseline anyway.
#   --allow-display-recording
#               When the VM window cannot be recorded, record the whole main display. Off by
#               default: the display can show other windows and notifications.
#
# Exit: 0 every check passed and the comparison passed; 1 a check or the comparison
# failed, or the run gave no results; 2 bad input or a missing prerequisite.
#
# Trust boundary: the VM output is untrusted text. Only a line of the fixed form
# `CHECKPOINT NN-slug pass|FAIL|skip` is acted on, and only NN-slug reaches a path, after a
# pattern check. The report holds the macOS version and the result lines, no address or
# identifier.

set -euo pipefail

ROOT="$(cd -- "$(dirname -- "$0")/../.." && pwd -P)"
readonly ROOT
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$ROOT/scripts/vm/lib.sh"
readonly VMSSH="$ROOT/scripts/vm/vm-ssh.sh"
readonly BIN="$ROOT/.device-checks/bin"
readonly POLL_SECONDS=2

die() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 2
}
usage() { sed -n '15,26p' "$0" >&2; }

from=""
accept=false
force_accept=false
allow_display=false
while (($#)); do
    case "$1" in
        --from)
            (($# >= 2)) && [[ "$2" =~ ^[0-9]{1,3}$ && "$2" -gt 0 ]] || {
                usage
                die "--from needs a step number"
            }
            from="$2"
            shift 2
            ;;
        --accept)
            accept=true
            shift
            ;;
        --force-accept)
            force_accept=true
            shift
            ;;
        --allow-display-recording)
            allow_display=true
            shift
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            usage
            die "unknown argument"
            ;;
    esac
done

require_host
for tool in swiftc codesign screencapture nc python3; do
    command -v "$tool" >/dev/null || die "$tool not found"
done

# serve-build.sh serves the scripts and the build the VM fetches; fail early with the fix.
if ! nc -z "$UTM_HOST" "$SERVE_PORT" 2>/dev/null && ! nc -z 127.0.0.1 "$SERVE_PORT" 2>/dev/null; then
    die "nothing listens on port $SERVE_PORT; start it first: scripts/vm/serve-build.sh --build"
fi

umask 077
scratch="$(mktemp -d)"
readonly scratch
rec_pid=""
RUN=""
interrupted=false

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

cleanup() {
    local status=$?
    stop_recording
    rm -rf -- "$scratch"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 143' TERM
# The first Ctrl-C ends the polling and goes on to the report; the second one quits.
trap 'if $interrupted; then exit 130; fi; interrupted=true' INT

# build_tool SOURCE OUTPUT: compiles when the output is missing or older than the source.
build_tool() {
    [[ -f "$1" ]] || return 1
    if [[ ! -x "$2" || "$1" -nt "$2" ]]; then
        swiftc -O -target arm64-apple-macos26 "$1" -o "$2" >"$scratch/build.log" 2>&1 \
            && codesign -s - -f "$2" >>"$scratch/build.log" 2>&1
    fi
}

mkdir -p -- "$BIN"
chmod 700 "$ROOT/.device-checks" 2>/dev/null || true
build_tool "$ROOT/scripts/vm/window-id.swift" "$BIN/window-id" || die "window-id could not be built"
compare_built=true
build_tool "$ROOT/scripts/device/compare-screens.swift" "$BIN/compare-screens" || compare_built=false

window_id() {
    local id
    id="$("$BIN/window-id" "${1:-macOS}" 2>/dev/null)" || return 1
    [[ "$id" =~ ^[0-9]{1,10}$ ]] || return 1
    printf '%s\n' "$id"
}
win="$(window_id)" || die "no UTM window titled macOS on screen (is the VM running, and does this terminal have Screen Recording permission?)"

macos="$("$VMSSH" run sw_vers -productVersion)" || die "vm-ssh.sh cannot reach the VM"
macos="$(printf '%s' "$macos" | tr -d '[:space:]')"
[[ "$macos" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || die "unexpected macOS version from the VM"

timestamp="$(date +%Y%m%d-%H%M%S)"
RUN="$ROOT/.device-checks/runs/$timestamp-vm-macos$macos"
BASELINE="$ROOT/.device-checks/baselines/vm/macos$macos"
mkdir -p -- "$RUN/screens"
printf 'run folder %s\n' "${RUN#"$ROOT"/}"

# --- recording -------------------------------------------------------------------------

# A background job of a non-interactive shell ignores SIGINT, and screencapture saves the
# video on SIGINT; perl restores the default before it execs the tool.
start_recording() {
    /usr/bin/perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or exit 127' -- screencapture "$@" "$RUN/recording.mov" \
        >"$RUN/recording.log" 2>&1 &
    rec_pid=$!
    sleep 3
    kill -0 "$rec_pid" 2>/dev/null
}
recording="recording.mov (VM window)"
if ! start_recording -v "-l$win"; then
    wait "$rec_pid" 2>/dev/null || true
    rec_pid=""
    recording="unavailable"
    if $allow_display; then
        printf 'note  window recording failed; recording the main display\n'
        if start_recording -v; then
            recording="recording.mov (main display)"
        else
            wait "$rec_pid" 2>/dev/null || true
            rec_pid=""
        fi
    fi
    [[ "$recording" != "unavailable" ]] || printf 'note  recording unavailable\n'
fi

# --- run -------------------------------------------------------------------------------

"$VMSSH" stop >/dev/null 2>&1 || true
if [[ -n "$from" ]]; then
    "$VMSSH" start zsh -c "curl -fsS http://$UTM_HOST:$SERVE_PORT/vm-scripts.zip -o v && ditto -x -k v . && vm/run-checks.sh --from $from"
else
    "$VMSSH" start zsh -c "curl -fsS http://$UTM_HOST:$SERVE_PORT/i -o i && zsh i"
fi

: >"$scratch/buf"
handled=0
ended_polls=0
failed_polls=0
finished=false
checkpoints=0
while ! $interrupted && ! $finished; do
    if "$VMSSH" out >"$scratch/chunk" 2>/dev/null; then
        failed_polls=0
    else
        failed_polls=$((failed_polls + 1))
        # While the network filter restarts, ssh resets for a moment; give up only after a minute.
        ((failed_polls < 30)) || {
            printf 'note  the VM stopped answering\n'; break
        }
        sleep "$POLL_SECONDS" || true
        continue
    fi
    if [[ -s "$scratch/chunk" ]]; then
        cat -- "$scratch/chunk"
        cat -- "$scratch/chunk" >>"$scratch/buf"
    fi
    total="$(wc -l <"$scratch/buf" | tr -d ' ')"
    while ((handled < total)); do
        handled=$((handled + 1))
        line="$(sed -n "${handled}p" "$scratch/buf")"
        if [[ "$line" =~ ^CHECKPOINT\ ([0-9]{2}-[a-z0-9-]{0,40})\ (pass|FAIL|skip)$ ]]; then
            name="${BASH_REMATCH[1]}"
            win_now="$(window_id)" || win_now="$win"
            screencapture -x -o "-l$win_now" "$RUN/screens/vm-$name.png" 2>/dev/null || true
            checkpoints=$((checkpoints + 1))
        elif [[ "$line" == *"When you are done: vm/collect-report.sh"* ]]; then
            finished=true
        fi
    done
    # vm-ssh.sh prints [session ended] when it cannot see the process; one reading can be a
    # reset connection, so only three in a row count.
    if grep -qF '[session ended]' "$scratch/chunk"; then
        ended_polls=$((ended_polls + 1))
        ((ended_polls < 3)) || break
    else
        ended_polls=0
    fi
    $finished || sleep "$POLL_SECONDS" || true
done

stop_recording
"$VMSSH" stop >/dev/null 2>&1 || true

# --- results, comparison, report -------------------------------------------------------

# A results file from an earlier run stays in the VM when this run ends early, so it counts
# only after the summary marker.
have_results=false
if $finished && "$VMSSH" run cat wardaxis-checks/results.txt >"$RUN/results.txt" 2>/dev/null && [[ -s "$RUN/results.txt" ]]; then
    have_results=true
else
    rm -f -- "$RUN/results.txt"
fi

compare_rc=0
compare_note=""
if $compare_built; then
    compare_args=(--run "$RUN/screens" --baseline "$BASELINE"
        --expectations "$ROOT/scripts/device/expectations.json" --report "$RUN/compare.md")
    compare_args+=(--min-checkpoints 1)
    if $accept; then
        mkdir -p -- "$BASELINE"
        compare_args+=(--accept)
        ! $force_accept || compare_args+=(--force)
    fi
    "$BIN/compare-screens" "${compare_args[@]}" >"$RUN/compare.log" 2>&1 || compare_rc=$?
else
    compare_rc=2
    compare_note="compare-screens could not be built"
fi

n_pass=0 n_fail=0 n_skip=0
if $have_results; then
    n_pass="$(grep -c '^pass' "$RUN/results.txt" || true)"
    n_fail="$(grep -c '^FAIL' "$RUN/results.txt" || true)"
    n_skip="$(grep -c '^skip' "$RUN/results.txt" || true)"
fi

{
    printf '# VM check %s\n\n' "$timestamp"
    printf -- '- VM: macOS %s\n' "$macos"
    if $have_results; then
        printf -- '- Checks: %s pass, %s FAIL, %s skip\n' "$n_pass" "$n_fail" "$n_skip"
    else
        printf -- '- Checks: no results (the run did not reach the summary%s)\n' "$($interrupted && printf ', interrupted')"
    fi
    printf -- '- Checkpoint screenshots: %s\n' "$checkpoints"
    printf -- '- Recording: %s\n' "$recording"
    printf -- '- Baseline: %s%s\n' "${BASELINE#"$ROOT"/}" "$($accept && printf ' (updated with --accept)')"
    printf -- '- Comparison exit: %d%s\n\n' "$compare_rc" "${compare_note:+ ($compare_note)}"
    if $have_results; then
        printf '## Results\n\n```\n'
        cat -- "$RUN/results.txt"
        printf '```\n\n'
    fi
    printf '## Comparison\n\n'
    if [[ -f "$RUN/compare.md" ]]; then cat -- "$RUN/compare.md"; else printf 'No comparison report.\n'; fi
} >"$RUN/report.md"

printf '\nReport: %s\n' "${RUN#"$ROOT"/}/report.md"
if ! $have_results || ((n_fail > 0)) || ((compare_rc != 0)); then
    exit 1
fi
