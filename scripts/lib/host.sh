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

# build_tool SOURCE OUTPUT LOG: compiles a helper when the output is missing or older than the
# source, and signs it ad hoc. The compiler output goes to LOG.
build_tool() {
    [[ -f "$1" ]] || return 1
    if [[ ! -x "$2" || "$1" -nt "$2" ]]; then
        swiftc -O -target arm64-apple-macos26 "$1" -o "$2" >"$3" 2>&1 \
            && codesign -s - -f "$2" >>"$3" 2>&1
    fi
}
