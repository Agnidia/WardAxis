#!/bin/bash
# Runs the macOS VM checks (run-checks.sh) from the development Mac with the VM window
# recorded and one screenshot per CHECKPOINT line, then compares the screenshots with the
# accepted baseline and writes a report (docs/TEST-DEVICES.md, ADR 0039).
# Runs on the Mac, never in the VM. Starts serve-build.sh --build unless one already runs;
# vm-ssh.sh must reach the VM (scripts/preflight.sh vm). The Mac terminal needs the Screen Recording permission: without it
# the window title is hidden and the recording stays empty.
#
# With --auto, vm-operator.sh takes the steps in System Settings, macOS prompts and Safari, and a
# step it cannot take is a failed check. Leave the Mac alone meanwhile: the clicks bring the VM
# window to the front. Without --auto this script answers no prompt. It prints the VM output as it arrives; the operator
# answers with `vm-ssh.sh send [TEXT]` and takes System Settings, macOS prompts and the VM
# test account password as Test on the VM in AGENTS.md says. A screenshot is taken when
# the script reads a CHECKPOINT line, up to 2 s after the step outcome, so a prompt the
# operator answers at once can already be gone from the picture.
#
# Usage: run-recorded.sh [--suite changed|all|GROUP[,GROUP...]] [--auto] [--from N] [--accept [--force-accept]] [--allow-display-recording]
#   --suite     changed (default): the groups of run-checks.sh that the uncommitted files
#               touch, from scripts/lib/changed-checks.sh. all: every step. Or names:
#               network-filter, dns, safari. The Logs step always runs.
#   --auto      Ask no person (see above).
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
# failed, or the run gave no results; 2 bad input or a missing prerequisite; 3 changed
# selected nothing, which is no pass.
#
# Trust boundary: the VM output is untrusted text. Only two fixed forms are acted on.
# `CHECKPOINT NN-slug pass|FAIL|skip`: only NN-slug reaches a path, after a pattern check. With
# --auto `OPERATOR NUMBER ACTION [HOST]`: vm-operator.sh accepts a closed list of actions, and all
# of them stay inside the VM window. The report holds the macOS version and the result lines, no address or
# identifier.

set -euo pipefail

ROOT="$(cd -- "$(dirname -- "$0")/../.." && pwd -P)"
readonly ROOT
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$ROOT/scripts/vm/lib.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/host.sh
source "$ROOT/scripts/lib/host.sh"
readonly VMSSH="$ROOT/scripts/vm/vm-ssh.sh"
readonly BIN="$ROOT/.device-checks/bin"
readonly POLL_SECONDS=2

usage() { sed -n '17,33p' "$0" >&2; }

from=""
auto=false
suite="changed"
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
        --suite)
            (($# >= 2)) || {
                usage
                die "--suite needs a value"
            }
            suite="$2"
            shift 2
            ;;
        --auto)
            auto=true
            shift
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

resolve_suite "$suite" vm "$VM_ALL"
printf 'groups %s\n' "$GROUPS_RUN"

require_host
for tool in swiftc codesign screencapture nc python3; do
    command -v "$tool" >/dev/null || die "$tool not found"
done

preflight=(vm)
! $auto || preflight+=(--auto)
"$ROOT/scripts/preflight.sh" "${preflight[@]}" || die "not ready; see the TODO lines"

umask 077
scratch="$(mktemp -d)"
readonly scratch
rec_pid=""
serve_pid=""
RUN=""
interrupted=false

cleanup() {
    local status=$?
    stop_recording
    # Its child first: bash ends without a trap while it waits for xcodebuild, which would run on.
    if [[ -n "$serve_pid" ]]; then
        pkill -TERM -P "$serve_pid" 2>/dev/null || true
        kill -TERM "$serve_pid" 2>/dev/null || true
    fi
    rm -rf -- "$scratch"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 143' TERM
# The first Ctrl-C ends the polling and goes on to the report; the second one quits.
trap 'if $interrupted; then exit 130; fi; interrupted=true' INT

# serve-build.sh serves the scripts and the build that the VM fetches. One that already runs keeps
# running after this script.
build_line="served by a serve-build.sh that already ran; it can be an old build"
if ! port_in_use "$SERVE_PORT"; then
    build_line="built for this run"
    printf 'Building and serving WardAxis...\n'
    "$ROOT/scripts/vm/serve-build.sh" --build >"$scratch/serve.log" 2>&1 &
    serve_pid=$!
    until grep -q '^Or type' "$scratch/serve.log"; do
        kill -0 "$serve_pid" 2>/dev/null || {
            tail -n 20 "$scratch/serve.log" >&2
            serve_pid=""
            die "serve-build.sh ended"
        }
        ! $interrupted || exit 130
        sleep 1
    done
fi

mkdir -p -- "$BIN"
chmod 700 "$ROOT/.device-checks" 2>/dev/null || true
build_tool "$ROOT/scripts/vm/window-id.swift" "$BIN/window-id" "$scratch/build.log" || die "window-id could not be built"
compare_built=true
build_tool "$ROOT/scripts/device/compare-screens.swift" "$BIN/compare-screens" "$scratch/build.log" || compare_built=false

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
# Fixed group names only: resolve_suite dropped or refused anything else.
only="--only ${GROUPS_RUN// /,}"
! $auto || only="$only --auto"
if [[ -n "$from" ]]; then
    "$VMSSH" start zsh -c "curl -fsS http://$UTM_HOST:$SERVE_PORT/vm-scripts.zip -o v && ditto -x -k v . && vm/run-checks.sh --from $from $only"
else
    "$VMSSH" start zsh -c "curl -fsS http://$UTM_HOST:$SERVE_PORT/i -o i && zsh i $only"
fi

: >"$scratch/buf"
handled=0
ended_polls=0
failed_polls=0
finished=false
checkpoints=0
operator_stopped=false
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
        elif $auto && [[ "$line" =~ ^OPERATOR\ ([0-9]{1,4})\ ([a-z-]{3,24})(\ ([a-z0-9.-]{1,64}))?$ ]]; then
            request="${BASH_REMATCH[1]}"
            action="${BASH_REMATCH[2]}"
            host="${BASH_REMATCH[4]:-}"
            reply=no
            if ! $operator_stopped; then
                operator_rc=0
                "$ROOT/scripts/vm/vm-operator.sh" "$action" ${host:+"$host"} || operator_rc=$?
                case "$operator_rc" in
                    0) reply=ok ;;
                    # Each further try could lock the VM account.
                    3) operator_stopped=true ;;
                esac
            fi
            printf 'operator %s %s: %s\n' "$action" "$host" "$reply"
            "$VMSSH" send "$request $reply" || printf 'note  the answer did not reach the VM\n'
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
    printf -- '- Suite: %s (ran %s%s)\n' "$suite" "$GROUPS_RUN" "${from:+, from step $from}"
    printf -- '- Build: %s\n' "$build_line"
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
    if [[ -n "$GROUPS_WHY" ]]; then
        # shellcheck disable=SC2016 # The backticks are Markdown.
        printf '## Selected by\n\n```\n%s\n```\n\n' "$GROUPS_WHY"
    fi
    printf '## Comparison\n\n'
    if [[ -f "$RUN/compare.md" ]]; then cat -- "$RUN/compare.md"; else printf 'No comparison report.\n'; fi
} >"$RUN/report.md"

printf '\nReport: %s\n' "${RUN#"$ROOT"/}/report.md"
if ! $have_results || ((n_fail > 0)) || ((compare_rc != 0)); then
    exit 1
fi
