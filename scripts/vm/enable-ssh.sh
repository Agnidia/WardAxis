#!/bin/bash
# Lets the development Mac reach this test VM over ssh with its VM key (vm-ssh.sh), and
# checks what the in-app automation of run-checks.sh needs. Runs inside the VM, once per
# VM; serve-build.sh serves the one-liner `s` that pipes the public key in.
#
# Usage: enable-ssh.sh < PUBLIC_KEY
#
# Trust boundary: the VM accepts only the one ed25519 key, only from the host address on
# the UTM shared network, and without forwarding (authorized_keys options). Password login
# is not touched. Remote Login and the Accessibility permission stay changes the tester
# makes in System Settings; this script only checks them and opens the pane.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
readonly DIR
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"
require_vm

readonly HOST="192.168.64.1"
readonly OPTIONS="from=\"$HOST\",no-port-forwarding,no-agent-forwarding,no-X11-forwarding"

key="$(head -c 600 | tr -d '\r')"
# One line of an ed25519 public key and an optional plain comment; nothing a shell or
# sshd would read as options.
[[ "$key" =~ ^ssh-ed25519\ [A-Za-z0-9+/]{68}(\ [A-Za-z0-9@._-]{1,64})?$ ]] \
    || fail "stdin is not one ed25519 public key"
blob="$(cut -d' ' -f2 <<<"$key")"

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
touch "$HOME/.ssh/authorized_keys"
chmod 600 "$HOME/.ssh/authorized_keys"
if grep -qF "$blob" "$HOME/.ssh/authorized_keys"; then
    pass "the Mac's VM key is already allowed"
else
    printf '%s %s\n' "$OPTIONS" "$key" >>"$HOME/.ssh/authorized_keys"
    pass "allowed the Mac's VM key, from $HOST only"
fi

if nc -z -G 2 127.0.0.1 22 2>/dev/null; then
    pass "Remote Login is on"
else
    open "x-apple.systempreferences:com.apple.Sharing-Settings.extension"
    note "turn on Remote Login in System Settings -> General -> Sharing (opened), with Allow full disk access for remote users (install-build.sh needs it), then run this again"
fi

# ssh sessions run under sshd-keygen-wrapper, which macOS asks about for Accessibility.
if [[ -x "$DIR/wardaxis-ax" ]] && "$DIR/wardaxis-ax" check; then
    pass "this session may use Accessibility"
else
    note "for in-app automation over ssh, run on the Mac: vm-ssh.sh run vm/wardaxis-ax prompt; then turn on sshd-keygen-wrapper in System Settings -> Privacy & Security -> Accessibility. run-checks.sh asks the tester instead until then"
fi
printf 'This VM: %s@%s\n' "$(id -un)" "$(ipconfig getifaddr en0 2>/dev/null || echo '?')"
