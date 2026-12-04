#!/bin/bash
# Samples the CPU use of the running WardAxis app once a second and fails when the
# average is above a limit. Catches a busy loop, such as the filter tab reading the
# configuration again on each change it causes itself (ADR 0026 D6).
# Runs inside the macOS test VM; reads only.
#
# Usage: watch-cpu.sh [SECONDS] [MAX_AVERAGE_PERCENT]
#   SECONDS               How long to sample (default 60)
#   MAX_AVERAGE_PERCENT   Highest accepted average (default 5)
# Leave the app on the screen under test and change nothing while it runs.

set -euo pipefail

readonly SECONDS_TO_WATCH="${1:-60}"
readonly LIMIT="${2:-5}"

DIR="$(cd "$(dirname "$0")" && pwd)"
readonly DIR
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"

[[ "$SECONDS_TO_WATCH" =~ ^[0-9]+$ && "$SECONDS_TO_WATCH" -gt 0 ]] || fail "SECONDS must be a positive whole number"
[[ "$LIMIT" =~ ^[0-9]+([.][0-9]+)?$ ]] || fail "MAX_AVERAGE_PERCENT must be a number"

require_vm
pid="$(pgrep -x WardAxis | head -1 || true)"
[[ -n "$pid" ]] || fail "WardAxis is not running"

printf 'Sampling WardAxis (pid %s) for %ss...\n' "$pid" "$SECONDS_TO_WATCH"
samples=()
for _ in $(seq 1 "$SECONDS_TO_WATCH"); do
    cpu="$(ps -o %cpu= -p "$pid" 2>/dev/null | tr -d ' ')" || fail "WardAxis quit during the sample"
    samples+=("$cpu")
    sleep 1
done

read -r average peak < <(printf '%s\n' "${samples[@]}" | awk '{ sum += $1; if ($1 > max) max = $1 } END { printf "%.1f %.1f\n", sum / NR, max }')
printf 'average %s%%, peak %s%%, limit %s%%\n' "$average" "$peak" "$LIMIT"
awk -v a="$average" -v l="$LIMIT" 'BEGIN { exit !(a <= l) }' || fail "average CPU $average% is above $LIMIT%"
printf 'ok    CPU stays low\n'
