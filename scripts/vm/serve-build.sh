#!/bin/bash
# Serves a WardAxis build and the scripts in this folder to the macOS test VM.
# Runs on the development Mac, never in the VM (docs/TEST-DEVICES.md).
#
# Usage: serve-build.sh [--build] [APP]
#   --build   Build the WardAxis scheme (Debug, macOS) first
#   APP       The WardAxis.app to serve (default: the Debug build in DerivedData)
#
# Trust boundary: the server listens on the UTM shared network address only, never on
# every interface, and serves a temporary copy, not the repository. The VM checks the
# code signature before it installs anything (install-build.sh). Stop it with Ctrl-C.
#
# In the VM:
#   curl -fsSO http://192.168.64.1:8765/vm-scripts.zip && ditto -x -k vm-scripts.zip .
#   EXPECTED_TEAM=<team ID> vm/install-build.sh && vm/run-checks.sh
# or, the same two commands from the served file `i`:
#   curl -so i -x 192.168.64.1 x/i; zsh i
# That line has no shifted character: an agent that types into the VM display through
# synthetic key presses (Orca) loses Shift, so it cannot type ':', '_' or capitals.
# `-x` makes curl ask the host on port 1080, its default proxy port.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
readonly DIR ROOT
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"
# shellcheck source-path=SCRIPTDIR source=../lib/host.sh
source "$ROOT/scripts/lib/host.sh"
readonly HOST="$UTM_HOST"
readonly PORT="$SERVE_PORT"
readonly SHIM_PORT="1080"

require_host
grep -qF "inet $HOST " <<<"$(ifconfig)" || fail "no interface has $HOST; start the VM with the UTM shared network"

build=0
if [[ "${1:-}" == "--build" ]]; then
    build=1
    shift
fi
APP="${1:-}"
# The flags trust only the package versions pinned in Package.resolved (AGENTS.md).
xcodebuild_debug() {
    xcodebuild -project "$ROOT/WardAxis.xcodeproj" -scheme WardAxis -configuration Debug \
        -destination 'platform=macOS' -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile "$@"
}
if [[ "$build" == "1" ]]; then
    [[ -z "$APP" ]] || fail "pass either --build or APP, not both"
    printf 'Building WardAxis (Debug, macOS)...\n'
    # The Safari steps of run-checks.sh turn the URL filter on to store its policy.
    use_placeholder_pir
    xcodebuild_debug ${pir_build_settings[@]+"${pir_build_settings[@]}"} build -quiet || fail "the build failed"
fi
if [[ -z "$APP" ]]; then
    products="$(xcodebuild_debug -showBuildSettings 2>/dev/null | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')"
    APP="$products/WardAxis.app"
fi
[[ -d "$APP" ]] || fail "$APP not found; build the WardAxis scheme (Debug, macOS) first"
codesign --verify --deep --strict "$APP" || fail "$APP does not verify"

SERVE="$(mktemp -d "${TMPDIR:-/tmp}/wardaxis-vm.XXXXXX")"
trap 'rm -rf "$SERVE"' EXIT
ditto -c -k --keepParent "$APP" "$SERVE/WardAxis-Debug.zip"
# Only the scripts that run in the VM; the Mac-side ones stay here.
mkdir "$SERVE/vm"
for script in "$DIR"/*.sh; do
    case "$(basename "$script")" in
        serve-build.sh | vm-ssh.sh | vm-operator.sh | run-recorded.sh) ;;
        *) cp "$script" "$SERVE/vm/" ;;
    esac
done
# The Accessibility helper run-checks.sh presses the app's controls with. Ad-hoc signed:
# it runs only in the test VM, under the permission granted there to sshd-keygen-wrapper.
swiftc -O -target arm64-apple-macos26 "$DIR/ax/wardaxis-ax.swift" -o "$SERVE/vm/wardaxis-ax" \
    || fail "wardaxis-ax does not build"
codesign -s - -f "$SERVE/vm/wardaxis-ax" 2>/dev/null || fail "wardaxis-ax could not be signed"
(cd "$SERVE" && ditto -c -k --norsrc --keepParent vm vm-scripts.zip && rm -r vm)

TEAM="$(team_of "$APP")"
[[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || fail "$APP has no valid signing team"
# The same two commands as printed below, for the typed one-liner. Its arguments go to
# run-checks.sh (run-recorded.sh passes --only).
printf 'curl -fsSO http://%s:%s/vm-scripts.zip && ditto -x -k vm-scripts.zip .\nEXPECTED_TEAM=%s vm/install-build.sh && vm/run-checks.sh "$@"\n' \
    "$HOST" "$PORT" "$TEAM" >"$SERVE/i"

# The public half of the VM ssh key (vm-ssh.sh), for enable-ssh.sh. The private half
# never leaves the Mac.
if [[ -f "$VM_KEY.pub" ]]; then
    cp "$VM_KEY.pub" "$SERVE/k"
    printf 'curl -fsSO http://%s:%s/vm-scripts.zip && ditto -x -k vm-scripts.zip . && curl -fsS http://%s:%s/k | vm/enable-ssh.sh\n' \
        "$HOST" "$PORT" "$HOST" "$PORT" >"$SERVE/s"
fi

printf 'Serving %s and the VM scripts on http://%s:%s/\n' "$(basename "$APP")" "$HOST" "$PORT"
printf 'In the VM:\n  curl -fsSO http://%s:%s/vm-scripts.zip && ditto -x -k vm-scripts.zip .\n' "$HOST" "$PORT"
printf '  EXPECTED_TEAM=%s vm/install-build.sh && vm/run-checks.sh\n' "$TEAM"
printf 'Or type: curl -so i -x %s x/i; zsh i\n  After the run: vm/collect-report.sh, then vm/cleanup.sh\n' "$HOST"
[[ -f "$SERVE/s" ]] && printf 'Once per VM, for ssh from the Mac (vm-ssh.sh): curl -so s -x %s x/s; zsh s\n' "$HOST"
printf '\n'
# Port 1080 serves the same folder by base name: through `-x`, curl sends the absolute
# URL, which the stock handler would map to a path under "http:/". Base names only, so
# a request never leaves the folder.
python3 -I -c '
import http.server, os, sys, urllib.parse
root = sys.argv[1]
class Handler(http.server.SimpleHTTPRequestHandler):
    def translate_path(self, path):
        return os.path.join(root, os.path.basename(urllib.parse.urlsplit(path).path))
    def log_message(self, *args):
        pass
http.server.ThreadingHTTPServer((sys.argv[2], int(sys.argv[3])), lambda *a: Handler(*a, directory=root)).serve_forever()
' "$SERVE" "$HOST" "$SHIM_PORT" &
shim=$!
python3 -I -m http.server "$PORT" --bind "$HOST" --directory "$SERVE" &
server=$!
# Both in the background: bash runs a trap only after its foreground command ends, so a stopped
# script would leave the server on the port, with an old build.
trap 'kill "$shim" "$server" 2>/dev/null; rm -rf "$SERVE"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
wait "$server"
