#!/bin/bash
# Runs the VM scripts from the development Mac over ssh, so nobody types into the VM.
# Runs on the Mac, never in the VM (docs/TEST-DEVICES.md).
#
# Usage: vm-ssh.sh key                  create the VM key once (no passphrase)
#        vm-ssh.sh run COMMAND...       run COMMAND in the VM home folder, print its output
#        vm-ssh.sh start COMMAND...     start COMMAND in a session that waits for answers
#        vm-ssh.sh send [TEXT]          answer the session: TEXT and Return
#        vm-ssh.sh out                  print the session output added since the last out
#        vm-ssh.sh stop                 end the session
# The VM is $WARDAXIS_VM (default: the one other host on the UTM bridge), the user
# $WARDAXIS_VM_USER (default: test).
#
# Trust boundary: the key is used for this VM only (IdentitiesOnly), and the VM accepts
# it only from the host address (enable-ssh.sh). Host keys are kept in their own file, so
# a rebuilt VM is noticed, and both session folders are private to their user.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
readonly DIR
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"

readonly KEY="$VM_KEY"
readonly KNOWN="$HOME/.ssh/wardaxis-vm_known_hosts"
readonly SESSION="${TMPDIR:-/tmp}/wardaxis-vm-session"
readonly BRIDGE_HOST="$UTM_HOST"
# In the VM home folder; a fixed name, so no remote path comes from outside the script.
# shellcheck disable=SC2016 # Expands in the VM, to the VM user's home.
readonly REMOTE_SESSION='$HOME/.wardaxis-session'

require_host

vm_address() {
    if [[ -n "${WARDAXIS_VM:-}" ]]; then
        printf '%s\n' "$WARDAXIS_VM"
        return
    fi
    local found
    found="$(arp -an -i bridge100 2>/dev/null | sed -n 's/^? (\(192\.168\.64\.[0-9]*\)).*/\1/p' | grep -vxF "$BRIDGE_HOST" || true)"
    [[ "$(wc -l <<<"$found" | tr -d ' ')" == "1" && -n "$found" ]] \
        || fail "found ${found:-no} VM address on the UTM bridge; set WARDAXIS_VM"
    printf '%s\n' "$found"
}

ssh_vm() {
    [[ -f "$KEY" ]] || fail "no VM key; run: vm-ssh.sh key, then serve-build.sh and the VM one-liner s"
    # Resolved first: a failure inside the ssh arguments would leave the host empty, which is this Mac.
    local address
    address="$(vm_address)" || exit 1
    ssh -i "$KEY" -o IdentitiesOnly=yes -o UserKnownHostsFile="$KNOWN" -o StrictHostKeyChecking=accept-new \
        -o ConnectTimeout=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=12 "${WARDAXIS_VM_USER:-test}@$address" "$@"
}

# Joins the arguments into one remote command line, each one quoted, so a space or a
# shell character in an argument stays part of it.
remote_command() {
    local quoted
    quoted="$(printf '%q ' "$@")"
    printf 'cd && %s' "$quoted"
}

case "${1:-}" in
    key)
        if [[ -f "$KEY" ]]; then
            printf 'ok    %s exists\n' "$KEY"
        else
            ssh-keygen -q -t ed25519 -N '' -C wardaxis-vm -f "$KEY"
            printf 'ok    created %s; serve-build.sh now serves its public half\n' "$KEY"
        fi
        ;;
    run)
        shift
        (($#)) || fail "run: no command"
        ssh_vm -- "$(remote_command "$@")"
        ;;
    start)
        shift
        (($#)) || fail "start: no command"
        rm -rf "$SESSION"
        mkdir -m 700 "$SESSION"
        printf '0\n' >"$SESSION/read"
        # The session runs detached in the VM, so a connection the network filter drops
        # when it restarts ends nothing: send and out each open a new one. fd 3 holds the
        # pipe open for writing, so the command never reads end of file between answers.
        ssh_vm -- "cd && d=$REMOTE_SESSION
            if [ -f \$d/pid ] && kill -0 \$(cat \$d/pid) 2>/dev/null; then echo 'FAIL: a session runs; vm-ssh.sh stop first' >&2; exit 1; fi
            rm -rf \$d && mkdir -m 700 \$d && mkfifo -m 600 \$d/in && : >\$d/out || exit 1
            nohup /bin/sh -c 'exec 3<>\"\$0/in\"; exec \"\$@\" <&3 >\"\$0/out\" 2>&1' \$d $(printf '%q ' "$@") >/dev/null 2>&1 </dev/null &
            echo \$! >\$d/pid"
        printf 'ok    started; read with: vm-ssh.sh out\n'
        ;;
    send)
        [[ -f "$SESSION/read" ]] || fail "no session"
        ssh_vm -- "printf '%s\n' $(printf '%q' "${2:-}") >$REMOTE_SESSION/in"
        ;;
    out)
        [[ -f "$SESSION/read" ]] || fail "no session"
        read_bytes="$(cat "$SESSION/read")"
        chunk="$SESSION/chunk"
        ssh_vm -- "tail -c +$((read_bytes + 1)) $REMOTE_SESSION/out" >"$chunk"
        sed -E $'s/\r//g; s/\x1b\\[[0-9;]*[A-Za-z]//g' "$chunk"
        printf '%s\n' "$((read_bytes + $(wc -c <"$chunk" | tr -d ' ')))" >"$SESSION/read"
        if ! ssh_vm -- "kill -0 \$(cat $REMOTE_SESSION/pid) 2>/dev/null"; then
            printf '\n[session ended]\n'
        fi
        ;;
    stop)
        ssh_vm -- "d=$REMOTE_SESSION; [ -f \$d/pid ] && pkill -P \$(cat \$d/pid); [ -f \$d/pid ] && kill \$(cat \$d/pid); rm -rf \$d" 2>/dev/null || true
        rm -rf "$SESSION"
        printf 'ok    session ended\n'
        ;;
    *)
        sed -n '5,13p' "$0" >&2
        exit 2
        ;;
esac
