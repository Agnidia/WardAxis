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

set -euo pipefail

readonly HOST="192.168.64.1"
readonly PORT="8765"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
readonly DIR ROOT

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

[[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != "1" ]] || fail "run this on the development Mac, not in the VM"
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
    xcodebuild_debug build -quiet || fail "the build failed"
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
# Only the scripts that run in the VM; this one stays on the Mac.
mkdir "$SERVE/vm"
for script in "$DIR"/*.sh; do
    [[ "$(basename "$script")" == "serve-build.sh" ]] || cp "$script" "$SERVE/vm/"
done
(cd "$SERVE" && ditto -c -k --norsrc --keepParent vm vm-scripts.zip && rm -r vm)

printf 'Serving %s and the VM scripts on http://%s:%s/\n' "$(basename "$APP")" "$HOST" "$PORT"
printf 'In the VM:\n  curl -fsSO http://%s:%s/vm-scripts.zip && ditto -x -k vm-scripts.zip .\n' "$HOST" "$PORT"
printf '  EXPECTED_TEAM=%s vm/install-build.sh && vm/run-checks.sh\n  After the run: vm/collect-report.sh, then vm/cleanup.sh\n\n' \
    "$(codesign -dv "$APP" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}')"
python3 -I -m http.server "$PORT" --bind "$HOST" --directory "$SERVE"
