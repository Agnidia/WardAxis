#!/usr/bin/env bash
# Runs the on-device UI checks (scheme WardAxisDeviceChecks) on one paired iPhone, iPad or
# Apple TV, records the screen, exports the test screenshots and compares them with the
# accepted baseline (docs/TEST-DEVICES.md, ADR 0039).
# Runs on the development Mac. Needs Xcode (xcodebuild, devicectl, xcresulttool), python3
# and, for the url-filter suite, Docker. scripts/preflight.sh checks this first.
# Bash 3.2 compatible (macOS /bin/bash).
#
# Usage: device-check.sh --device UDID [--suite changed|all|NAME[,NAME...]] [--accept [--force-accept]] [--no-record]
#   --device UDID    A paired physical device (xcrun devicectl list devices).
#   --suite SUITE    changed (default): the suites that the uncommitted files touch, from
#                    scripts/lib/changed-checks.sh. all: every suite of the platform. Or names:
#                    tour, url-filter, dns-tunnel, safari. url-filter and safari need iOS or iPadOS.
#   --accept         Make this run's screenshots the new baseline. compare-screens refuses
#                    while a checkpoint fails or is missing.
#   --force-accept   With --accept, take the baseline anyway.
#   --no-record      Skip the screen recording.
#
# Exit: 0 ok; 1 the tests, the gate or the comparison failed, or a selected suite could not
# run; 2 bad input or a missing prerequisite; 3 changed selected nothing, which is no pass.
#
# Trust boundary: the UDID and the suite name come from argv and are matched against a
# fixed pattern before any command sees them. Each url-filter run makes its own PIR token and
# binds the server to the LAN address of this Mac, for that run only. The build gets both from
# Configurations/local.xcconfig (ignored by git), which the script writes owner-only and deletes at
# the end. A command line or an -xcconfig file would put the token into the build log. A
# local.xcconfig that the script did not write is never changed: then PIR_AUTH_TOKEN and PIR_BIND
# must be in the environment with the same values. They are checked for form, given to
# `docker compose up` alone and removed from the environment at once. The logs of the run are scanned for the token, and neither value is printed. The accepted-policy record is
# copied into a private scratch folder, reduced to its revision and a present/empty flag, and
# deleted. PIR logs are counted by request path and never shown. The report names the model,
# identifier, platform and OS version, never the device UDID (ADR 0039 D3).
#
# A failed or interrupted url-filter or safari run can leave the system filter on, and a filter left on
# sends the host of every URL to the PIR server. The script runs the turn-off test before it
# stops the server; when that fails, turning the filter off is a person step. A dns-tunnel run
# that ends the same way gets the tunnel's turn-off test, since a tunnel left on blocks example.net.

set -Eeuo pipefail
shopt -s inherit_errexit 2>/dev/null || true
trap 'printf >&2 "error: %s:%d: exit %d\n" "${BASH_SOURCE[0]}" "$LINENO" "$?"' ERR

ROOT="$(cd -- "$(dirname -- "$0")/../.." && pwd -P)"
readonly ROOT
readonly ACCEPTED_SOURCE="Library/Application Support/URLFilter/accepted-policy.json"
readonly RUN_XCCONFIG_MARK="// Written by scripts/device/device-check.sh for one run, and deleted at its end."
# shellcheck source-path=SCRIPTDIR source=../lib/host.sh
source "$ROOT/scripts/lib/host.sh"

note() { printf 'note  %s\n' "$1"; }
usage() { sed -n '10,21p' "$0" >&2; }

# --- arguments -------------------------------------------------------------------------

device=""
suite="changed"
accept=false
force_accept=false
record=true
while (($#)); do
    case "$1" in
        --device)
            (($# >= 2)) || {
                usage
                die "--device needs a value"
            }
            device="$2"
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
        --accept)
            accept=true
            shift
            ;;
        --force-accept)
            force_accept=true
            shift
            ;;
        --no-record)
            record=false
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

[[ -n "$device" ]] || {
    usage
    die "--device is required"
}
[[ "$device" =~ ^[0-9A-Fa-f-]{8,64}$ ]] || die "--device must be a UDID (hex digits and dashes only)"
! $force_accept || $accept || die "--force-accept needs --accept"

pir_token="${PIR_AUTH_TOKEN:-}"
pir_bind="${PIR_BIND:-}"
unset PIR_AUTH_TOKEN PIR_BIND

for tool in xcrun xcodebuild python3 swiftc codesign perl; do
    command -v "$tool" >/dev/null || die "$tool not found"
done
devicectl="$(xcrun -f devicectl)" || die "devicectl not found"
readonly devicectl

# --- state and teardown ----------------------------------------------------------------

umask 077
scratch="$(mktemp -d)"
readonly scratch

RUN=""
rec_pid=""
xc_pid=""
xc_rc=0
xc_started=false
interrupted=false
sig_status=0
pir_started=false
wrote_xcconfig=false
uses_url_filter=false
uses_dns_tunnel=false
uses_safari=false
teardown_done=false
teardown_failed=false

is_run_xcconfig() {
    [[ -f "$LOCAL_XCCONFIG" && ! -L "$LOCAL_XCCONFIG" && "$(head -n 1 "$LOCAL_XCCONFIG")" == "$RUN_XCCONFIG_MARK" ]]
}

pir_down() {
    $pir_started || return 0
    pir_started=false
    # rm -fs on the pir service only, not `down`: a dev stack of the same project keeps running.
    docker compose -f "$ROOT/Server/compose.yaml" --profile pir rm -fsv pir >/dev/null 2>&1 || true
}

# xc_command RESULT SUITE ACTION [OPTION...] sets xc_cmd. The command execs from perl, so a
# background job keeps the default SIGINT (a background job of a non-interactive shell ignores
# it) and the job id is the xcodebuild process that gets the signal. The PIR variables are
# removed again here in case a caller set them in between.
xc_cmd=()
xc_command() {
    local result="$1" suite_name="$2" action="$3"
    shift 3
    # shellcheck disable=SC2016 # Perl code: the $ is Perl's, not a shell expansion.
    xc_cmd=(/usr/bin/perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or exit 127' --
        env -u PIR_AUTH_TOKEN -u PIR_BIND "TEST_RUNNER_WARDAXIS_DEVICE_CHECKS=$suite_name"
        xcodebuild -project "$ROOT/WardAxis.xcodeproj" -scheme WardAxisDeviceChecks -configuration Debug
        -destination "id=$device" -resultBundlePath "$result"
        -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile
        ${pir_build_settings[@]+"${pir_build_settings[@]}"} "$@" "$action")
}

# Turns the system filter and the tunnel off again after a run that failed or was interrupted,
# while the PIR server still runs. Runs once.
person_steps_extra=""
ensure_filter_off() {
    ($uses_url_filter || $uses_safari || $uses_dns_tunnel) && $xc_started && ! $teardown_done || return 0
    $interrupted || ((xc_rc != 0)) || return 0
    teardown_done=true
    if grep -q 'BUILD FAILED' "$RUN/xcodebuild.log" 2>/dev/null; then
        note "the build failed before any test ran; the filter and the tunnel were not touched"
        return 0
    fi
    if $uses_url_filter || $uses_safari; then
        turn_off url-filter "URL filter" URLFilterDeviceUITests/testTurnFilterOff \
            "Turn the URL filter off on the device now (Settings, or the URL Filter tab); the turn-off test failed"
    fi
    if $uses_dns_tunnel; then
        turn_off dns-tunnel "DNS protection tunnel" DNSTunnelDeviceUITests/testTurnTunnelOff \
            "Turn DNS protection off on the device now (the DNS Protection tab, or Settings, VPN); the turn-off test failed"
    fi
}

# turn_off MODE NAME TEST PERSON_STEP runs one turn-off test and records a person step when it fails.
turn_off() {
    local mode="$1" name="$2" test="$3" step="$4" pid rc=0
    note "turning the $name off on the device"
    xc_command "$RUN/teardown-$mode.xcresult" "$mode" test-without-building "-only-testing:UITests/$test"
    "${xc_cmd[@]}" >"$RUN/teardown-$mode.log" 2>&1 &
    pid=$!
    for _ in $(seq 1 600); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.5
    done
    if kill -0 "$pid" 2>/dev/null; then
        kill -INT "$pid" 2>/dev/null || true
        sleep 5
        kill -KILL "$pid" 2>/dev/null || true
    fi
    wait "$pid" 2>/dev/null || rc=$?
    if ((rc != 0)); then
        teardown_failed=true
        person_steps_extra="${person_steps_extra:+$person_steps_extra; }$step"
        printf '\nPERSON STEP: %s.\n\n' "$step" >&2
    fi
}

cleanup() {
    local status=$?
    trap - ERR
    trap '' INT TERM
    stop_recording
    ensure_filter_off || true
    rm -rf -- "$scratch"
    ! $wrote_xcconfig || ! is_run_xcconfig || rm -f -- "$LOCAL_XCCONFIG"
    pir_down
    ! $teardown_failed || ((status != 0)) || status=1
    exit "$status"
}
trap cleanup EXIT

# xcodebuild gets the signal first, so it stops its test run and the teardown above still finds
# the device; a second signal kills it. Ctrl-C already reaches xcodebuild through the terminal's
# process group, so only TERM is forwarded.
on_signal() {
    local was_interrupted=$interrupted
    interrupted=true
    sig_status="$1"
    if [[ -n "$xc_pid" ]] && kill -0 "$xc_pid" 2>/dev/null; then
        if $was_interrupted; then
            kill -KILL "$xc_pid" 2>/dev/null || true
        elif [[ "$2" == forward ]]; then
            kill -INT "$xc_pid" 2>/dev/null || true
        fi
        return 0
    fi
    exit "$1"
}
trap 'on_signal 130 own' INT
trap 'on_signal 143 forward' TERM

"$devicectl" device info details --device "$device" --json-output "$scratch/details.json" >/dev/null 2>&1 \
    || die "device not found, not paired or not available (xcrun devicectl list devices)"

model=""
platform=""
os_version=""
product=""
while IFS='=' read -r key value; do
    case "$key" in
        model) model="$value" ;;
        platform) platform="$value" ;;
        os) os_version="$value" ;;
        product) product="$value" ;;
        error) die "$value" ;;
    esac
done < <(
    python3 -I - "$scratch/details.json" <<'PY'
import json, re, sys

with open(sys.argv[1], "rb") as handle:
    raw = handle.read(4_000_000)
try:
    result = json.loads(raw)["result"]
except (ValueError, KeyError, TypeError):
    print("error=unreadable device details")
    sys.exit(0)

props = result.get("properties", {}) if isinstance(result.get("properties"), dict) else {}
hardware = result.get("hardwareProperties") or props.get("hardware") or {}
device = result.get("deviceProperties") or {}
software = props.get("software") or {}
connection = result.get("connectionProperties") or props.get("connection") or {}

def clean(value, pattern):
    text = str(value or "")
    return text if re.fullmatch(pattern, text) else ""

if connection.get("pairingState") != "paired":
    print("error=device is not paired")
    sys.exit(0)
if hardware.get("reality", "physical") != "physical":
    print("error=device is not a physical device")
    sys.exit(0)
model = clean(hardware.get("marketingName"), r"[A-Za-z0-9 ().,+-]{1,80}")
platform = clean(hardware.get("platform"), r"[A-Za-z]{1,16}")
os_version = clean(device.get("osVersionNumber") or software.get("osVersionNumber"), r"[0-9A-Za-z.]{1,24}")
product = clean(hardware.get("productType"), r"[A-Za-z0-9,]{1,24}")
if not (model and platform and os_version):
    print("error=device details lack model, platform or OS version")
    sys.exit(0)
print("model=" + model)
print("platform=" + platform)
print("os=" + os_version)
print("product=" + product)
PY
)
[[ -n "$model" && -n "$platform" && -n "$os_version" ]] || die "device details incomplete"

slugify() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-40
}
model_slug="$(slugify "$model")"
platform_slug="$(slugify "$platform")"
[[ -n "$model_slug" && -n "$platform_slug" ]] || die "device name has no usable characters"

if [[ "$platform" == "tvOS" ]]; then
    resolve_suite "$suite" tvos "$TVOS_ALL"
else
    resolve_suite "$suite" ios "$DEVICE_ALL"
fi

# make_pir_settings: token and address for this run, unless the tester keeps a local.xcconfig.
make_pir_settings() {
    # One that a killed run left behind; the file of a run that still works stays.
    local owner
    if is_run_xcconfig; then
        owner="$(sed -nE '2s/^\/\/ process ([0-9]{1,10})$/\1/p' "$LOCAL_XCCONFIG")"
        if [[ -n "$owner" ]] && kill -0 "$owner" 2>/dev/null; then
            die "another device check (process $owner) uses the PIR server; wait for it"
        fi
        rm -f -- "$LOCAL_XCCONFIG"
    fi
    [[ ! -e "$LOCAL_XCCONFIG" && ! -L "$LOCAL_XCCONFIG" ]] || return 0
    pir_bind="$(lan_address)"
    [[ -n "$pir_bind" ]] || return 0
    pir_token="$(openssl rand -hex 24)"
    # noclobber: a file that appears in between is not overwritten. In xcconfig `//` starts a comment,
    # and `$()` between the slashes expands to nothing.
    # shellcheck disable=SC2016 # For Xcode, not for the shell.
    (set -o noclobber && printf '%s\n// process %s\nURL_FILTER_PIR_SERVER_URL = http:/$()/%s:%s\nURL_FILTER_PIR_TOKEN = %s\n' \
        "$RUN_XCCONFIG_MARK" "$$" "$pir_bind" "$PIR_PORT" "$pir_token" >"$LOCAL_XCCONFIG") \
        || die "Configurations/local.xcconfig could not be written"
    wrote_xcconfig=true
}

# pir_problem: prints why the url-filter suite cannot run, or nothing.
pir_problem() {
    if ! command -v docker >/dev/null; then
        printf 'docker not found (the url-filter suite needs the PIR server)'
    elif [[ ! -f "$LOCAL_XCCONFIG" && -z "$pir_token$pir_bind" ]]; then
        printf 'this Mac has no LAN address for the PIR server'
    elif [[ ! -f "$LOCAL_XCCONFIG" ]]; then
        printf 'Configurations/local.xcconfig is missing; see Configurations/local.xcconfig.example, or unset PIR_AUTH_TOKEN and PIR_BIND'
    elif [[ -z "$pir_token" || -z "$pir_bind" ]]; then
        printf 'Configurations/local.xcconfig is yours, so set PIR_AUTH_TOKEN (throwaway token, 16+ characters) and PIR_BIND (the Mac LAN IP) in the shell; see docs/TEST-DEVICES.md, URL filter check, step 1'
    elif [[ ! "$pir_token" =~ ^[A-Za-z0-9._~+/=-]{16,}$ ]]; then
        printf 'PIR_AUTH_TOKEN must be at least 16 characters from A-Za-z0-9._~+/=-'
    elif [[ ! "$pir_bind" =~ ^[0-9A-Fa-f:.]{2,45}$ ]]; then
        printf 'PIR_BIND must be an IP address'
    fi
}

# A suite the tester named must run or stop the script. One that `changed` or `all` selected leaves
# the other suites to run, and the run then fails at the end.
not_run=""
suites=""
for name in $GROUPS_RUN; do
    case "$name" in
        url-filter)
            [[ -n "$pir_token$pir_bind" ]] || make_pir_settings
            problem="$(pir_problem)"
            if [[ -n "$problem" ]]; then
                [[ "$suite" == changed || "$suite" == all ]] || die "$problem"
                not_run="url-filter: $problem"
                note "NOT RUN $not_run"
                continue
            fi
            uses_url_filter=true
            ;;
        dns-tunnel) uses_dns_tunnel=true ;;
        safari) uses_safari=true ;;
    esac
    suites="${suites:+$suites,}$name"
done
[[ -n "$suites" ]] || die "no selected suite can run"
"$ROOT/scripts/preflight.sh" device "$device" "$suites" || die "not ready; see the TODO lines"
! $uses_safari || use_placeholder_pir

timestamp="$(date +%Y%m%d-%H%M%S)"
RUN="$ROOT/.device-checks/runs/$timestamp-$model_slug-$os_version"
BASELINE="$ROOT/.device-checks/baselines/$model_slug/$platform_slug-$os_version"
BIN="$ROOT/.device-checks/bin"
mkdir -p -- "$RUN/screens" "$BIN"
chmod 700 "$ROOT/.device-checks"
note "run folder ${RUN#"$ROOT"/}"

# --- prerequisites for the url-filter suite --------------------------------------------

if $uses_url_filter; then
    # Set before the start: a failed --wait can leave the container behind. Named service: the
    # profile alone would also start postgres and server, which have none.
    pir_started=true
    PIR_AUTH_TOKEN="$pir_token" PIR_BIND="$pir_bind" \
        docker compose -f "$ROOT/Server/compose.yaml" --profile pir up -d --wait --build pir >"$RUN/docker.log" 2>&1 \
        || die "the PIR server did not start (see ${RUN#"$ROOT"/}/docker.log)"
fi

# --- recording -------------------------------------------------------------------------

recording="skipped (--no-record)"
rec_unavailable=false
if $record; then
    /usr/bin/perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or exit 127' -- \
        "$devicectl" device capture screen-record --device "$device" \
        --destination "$RUN/recording.mp4" >"$RUN/recording.log" 2>&1 &
    rec_pid=$!
    sleep 3
    if ! kill -0 "$rec_pid" 2>/dev/null; then
        rec_unavailable=true
        wait "$rec_pid" 2>/dev/null || true
        rec_pid=""
        note "devicectl recording unavailable; the XCTest video attachments are used instead"
    fi
fi

# --- tests -----------------------------------------------------------------------------

note "running $suites on $model ($platform $os_version)"
xc_command "$RUN/result.xcresult" "$suites" test
"${xc_cmd[@]}" >"$RUN/xcodebuild.log" 2>&1 &
xc_pid=$!
xc_started=true
wait "$xc_pid" || xc_rc=$?
if $interrupted; then
    for _ in $(seq 1 120); do
        kill -0 "$xc_pid" 2>/dev/null || break
        sleep 0.5
    done
    kill -KILL "$xc_pid" 2>/dev/null || true
    wait "$xc_pid" 2>/dev/null || true
    xc_pid=""
    exit "$sig_status"
fi
xc_pid=""

if ((xc_rc != 0)); then
    printf 'xcodebuild failed (exit %d); relevant lines of %s:\n' "$xc_rc" "${RUN#"$ROOT"/}/xcodebuild.log" >&2
    grep -E 'error:|FAILED|failed|\*\* ' "$RUN/xcodebuild.log" | tail -n 30 >&2 || true
    ensure_filter_off
fi

stop_recording
if $record && ! $rec_unavailable; then
    if [[ -s "$RUN/recording.mp4" ]]; then
        recording="recording.mp4"
    else
        rec_unavailable=true
        note "devicectl recording is empty; the XCTest video attachments are used instead"
    fi
fi

# --- screenshots -----------------------------------------------------------------------

screens_exported=0
videos_exported=0
want_videos=0
! $rec_unavailable || ! $record || want_videos=1
if [[ -d "$RUN/result.xcresult" ]]; then
    mkdir -p -- "$scratch/attachments"
    if xcrun xcresulttool export attachments --path "$RUN/result.xcresult" --output-path "$scratch/attachments" >/dev/null 2>&1; then
        # The exported files carry generated names; the manifest maps them to the names the
        # tests gave. Only names of the fixed form are taken, so no manifest value reaches a path.
        while IFS='=' read -r key value; do
            case "$key" in
                screens) screens_exported="$value" ;;
                videos) videos_exported="$value" ;;
            esac
        done < <(
            python3 -I - "$scratch/attachments" "$RUN/screens" "$RUN/recordings" "$want_videos" <<'PY'
import json, os, re, shutil, sys

source, screens, recordings, want_videos = sys.argv[1:5]
with open(os.path.join(source, "manifest.json"), "rb") as handle:
    manifest = json.loads(handle.read(16_000_000))
uuid = r"(_\d+)?_[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$"
shots = videos = 0
used = {}
for test in manifest if isinstance(manifest, list) else []:
    test_name = re.sub(r"\(\)$", "", str(test.get("testIdentifier", "")).split("/")[-1])
    if not re.fullmatch(r"[A-Za-z0-9._-]{1,80}", test_name):
        test_name = "test"
    for item in test.get("attachments", []):
        exported = str(item.get("exportedFileName", ""))
        if not re.fullmatch(r"[A-Za-z0-9._ -]{1,200}", exported):
            continue
        source_file = os.path.join(source, exported)
        if not os.path.isfile(source_file) or os.path.islink(source_file):
            continue
        extension = os.path.splitext(exported)[1].lower()
        if extension in (".mp4", ".mov", ".m4v"):
            if want_videos != "1":
                continue
            os.makedirs(recordings, exist_ok=True)
            used[test_name] = used.get(test_name, 0) + 1
            suffix = "" if used[test_name] == 1 else "-%d" % used[test_name]
            shutil.copyfile(source_file, os.path.join(recordings, test_name + suffix + extension))
            videos += 1
            continue
        stem, ext = os.path.splitext(str(item.get("suggestedHumanReadableName", "")))
        if ext.lower() not in (".png", ".jpg", ".jpeg", ".heic", ""):
            stem = stem + ext
        stem = re.sub(uuid, "", stem)
        if not re.fullmatch(r"(tour|uf|dt|sr)-[0-9]{2}-[A-Za-z0-9._-]{1,80}", stem):
            continue
        shutil.copyfile(source_file, os.path.join(screens, stem + (extension or ".png")))
        shots += 1
print("screens=%d" % shots)
print("videos=%d" % videos)
PY
        )
    fi
fi
((screens_exported > 0)) || note "no test screenshots exported"
if $record && $rec_unavailable; then
    if ((videos_exported > 0)); then
        recording="XCTest video attachments: $videos_exported in recordings/ (devicectl recording unavailable)"
    else
        recording="unavailable"
    fi
fi

"$devicectl" device capture screenshot --device "$device" --destination "$RUN/screens/zz-final.png" >/dev/null 2>&1 \
    || note "final screenshot unavailable"

# --- test summary ----------------------------------------------------------------------

gate_failures=""
add_gate() { gate_failures="${gate_failures:+$gate_failures; }$1"; }
((screens_exported > 0)) || add_gate "no screenshots exported"

tests_line="unavailable"
person_steps="none detected"
t_total="?" t_passed="?" t_failed="?" t_skipped="?" t_prompt=0 t_passcode=0 t_extension="" t_urlskips=0
if [[ -d "$RUN/result.xcresult" ]] \
    && xcrun xcresulttool get test-results summary --path "$RUN/result.xcresult" --compact >"$scratch/summary.json" 2>/dev/null; then
    xcrun xcresulttool get test-results tests --path "$RUN/result.xcresult" --compact >"$scratch/tests.json" 2>/dev/null \
        || : >"$scratch/tests.json"
    while IFS='=' read -r key value; do
        case "$key" in
            total) t_total="$value" ;;
            passed) t_passed="$value" ;;
            failed) t_failed="$value" ;;
            skipped) t_skipped="$value" ;;
            prompt) t_prompt="$value" ;;
            passcode) t_passcode="$value" ;;
            extension) t_extension="$value" ;;
            urlskips) t_urlskips="$value" ;;
        esac
    done < <(
        python3 -I - "$scratch/summary.json" "$scratch/tests.json" <<'PY'
import json, re, sys

with open(sys.argv[1], "rb") as handle:
    summary = json.loads(handle.read(16_000_000))
for key, field in (("total", "totalTestCount"), ("passed", "passedTests"),
                   ("failed", "failedTests"), ("skipped", "skippedTests")):
    value = summary.get(field)
    print("%s=%s" % (key, value if isinstance(value, int) else "?"))
# Only counts leave this script: the failure texts can hold app content.
prompt = passcode = 0
extension = ""
for failure in summary.get("testFailures", []) or []:
    text = str(failure.get("failureText", "")).lower()
    switch = re.search(r"safari extension is (on|off)", text)
    if switch:
        extension = switch.group(1)
    elif re.search(r"passcode|\bunlock|device is locked", text, re.I):
        passcode += 1
    elif re.search(r"system (alert|prompt|dialog)|springboard|allow|vpn|add configuration|permission", text):
        prompt += 1
print("passcode=%d" % passcode)
print("prompt=%d" % prompt)
print("extension=" + extension)

# A skip in the URL filter suite can mean a prompt the tests could not pass; the other suites
# skip on platform grounds (a tab or feature the platform lacks), which is no person step.
urlskips = 0
try:
    with open(sys.argv[2], "rb") as handle:
        tests = json.loads(handle.read(32_000_000))
except (ValueError, OSError):
    tests = {}

def walk(node, in_url_suite):
    global urlskips
    in_url_suite = in_url_suite or node.get("name") == "URLFilterDeviceUITests"
    if node.get("nodeType") == "Test Case" and node.get("result") == "Skipped" and in_url_suite:
        messages = [str(child.get("name", "")) for child in node.get("children", []) or []]
        if not any("Device checks off" in message for message in messages):
            urlskips += 1
    for child in node.get("children", []) or []:
        walk(child, in_url_suite)

for node in tests.get("testNodes", []) or []:
    walk(node, False)
print("urlskips=%d" % urlskips)
PY
    )
    tests_line="$t_total tests: $t_passed passed, $t_failed failed, $t_skipped skipped"
    if [[ "$t_passcode" =~ ^[0-9]+$ && "$t_passcode" -gt 0 ]]; then
        person_steps="$t_passcode failure(s) at a passcode or unlock prompt; unlock the device and enter the passcode when it asks, then re-run"
    elif [[ "$t_prompt" =~ ^[0-9]+$ && "$t_prompt" -gt 0 ]]; then
        person_steps="$t_prompt failure(s) at a system prompt (approval needed); approve it on the device, then re-run"
    elif [[ "$t_urlskips" =~ ^[0-9]+$ && "$t_urlskips" -gt 0 ]]; then
        person_steps="$t_urlskips URL filter test(s) skipped; a skip may mean a system prompt or passcode the tests could not pass"
    fi
    case "$t_extension" in
        on) person_steps="turn the WardAxis extension off in Safari's settings, then run --suite url-filter again" ;;
        off) person_steps="turn the WardAxis extension on in Safari's settings, then run --suite safari again" ;;
    esac
fi
if grep -qF 'because the device is locked' "$RUN/xcodebuild.log" 2>/dev/null; then
    person_steps="the device was locked; unlock it, keep it awake, then re-run"
elif grep -qF 'System is asleep' "$RUN/xcodebuild.log" 2>/dev/null; then
    person_steps="the device was asleep; wake it, keep it awake, then re-run"
fi
if [[ ! "$t_total" =~ ^[0-9]+$ ]]; then
    add_gate "test count unknown"
elif ((t_total == 0)); then
    add_gate "no tests ran"
elif [[ "$t_skipped" =~ ^[0-9]+$ ]] && ((t_skipped >= t_total)); then
    add_gate "all tests skipped"
fi
if [[ -n "$person_steps_extra" ]]; then
    if [[ "$person_steps" == "none detected" ]]; then
        person_steps="$person_steps_extra"
    else
        person_steps="$person_steps_extra; $person_steps"
    fi
fi

# --- URL filter record and PIR requests ------------------------------------------------

# The extension's bundle ID comes from the build settings, so it follows base.xcconfig; empty
# when it cannot be read, and the record is then reported unavailable rather than guessed.
urlfilter_bundle_id() {
    local cache="$BIN/urlfilter-bundle-id" id=""
    if [[ -f "$cache" && "$cache" -nt "$ROOT/Configurations/base.xcconfig" ]]; then
        id="$(head -c 200 "$cache")"
    fi
    if [[ ! "$id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
        id="$(env -u PIR_AUTH_TOKEN -u PIR_BIND xcodebuild -project "$ROOT/WardAxis.xcodeproj" -scheme WardAxisDeviceChecks \
            -configuration Debug -showBuildSettings 2>/dev/null | sed -n 's/^ *URL_FILTER_BUNDLE_ID = //p' | head -n 1 || true)"
        if [[ "$id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
            printf '%s\n' "$id" >"$cache"
        else
            id=""
        fi
    fi
    printf '%s' "$id"
}

accepted_line="not checked"
pir_line="not used"
if $uses_url_filter; then
    accepted_line="unavailable"
    extension_id="$(urlfilter_bundle_id)"
    if [[ -z "$extension_id" ]]; then
        note "the URL filter bundle ID could not be read from the build settings"
    elif "$devicectl" device copy from --device "$device" --domain-type appDataContainer \
        --domain-identifier "$extension_id" --source "$ACCEPTED_SOURCE" \
        --destination "$scratch/accepted.json" >/dev/null 2>&1 && [[ -f "$scratch/accepted.json" ]]; then
        revision="unreadable" document="unreadable"
        while IFS='=' read -r key value; do
            case "$key" in
                revision) revision="$value" ;;
                document) document="$value" ;;
            esac
        done < <(
            python3 -I - "$scratch/accepted.json" <<'PY'
import json, sys

with open(sys.argv[1], "rb") as handle:
    raw = handle.read(4_194_305)
revision = document = "unreadable"
if len(raw) <= 4_194_304:
    try:
        record = json.loads(raw)
        value = record.get("revision")
        if isinstance(value, int) and not isinstance(value, bool):
            revision = str(value)
        if "document" in record:
            document = "present" if record["document"] not in (None, "", {}, []) else "empty"
        else:
            document = "absent"
    except (ValueError, AttributeError):
        pass
print("revision=" + revision)
print("document=" + document)
PY
        )
        accepted_line="revision $revision, document $document"
    else
        note "accepted policy record not readable from the device"
    fi
    rm -f -- "$scratch/accepted.json"

    pir_line="unavailable"
    if docker compose -f "$ROOT/Server/compose.yaml" --profile pir logs --no-color pir >"$scratch/pir.log" 2>/dev/null; then
        # Paths only: a query value or body never reaches the report. The health check of the
        # container marks its requests, which say nothing about the device.
        grep -vF '?probe=container' "$scratch/pir.log" >"$scratch/pir-device.log" || true
        pir_line="$({ grep -oE 'hb\.request\.path=/[A-Za-z0-9._/-]{0,64}' "$scratch/pir-device.log" || true; } | cut -d= -f2 | sort | uniq -c | awk '{printf "%s%s %s", sep, $2, $1; sep=", "}')"
        pir_line="${pir_line:-none from the device}, refused $(grep -c 'HTTPError: Unauthorized' "$scratch/pir-device.log" || true)"
    fi
    rm -f -- "$scratch/pir.log" "$scratch/pir-device.log"
fi

# The logs of the run must not hold the token, which only docker compose up was given.
token_leak=false
if $uses_url_filter; then
    for log in "$RUN"/*.log; do
        [[ -f "$log" ]] || continue
        if grep -qFf <(printf '%s\n' "$pir_token") "$log"; then
            token_leak=true
            printf 'FAIL: token found in %s\n' "${log#"$ROOT"/}" >&2
        fi
    done
fi

# --- comparison ------------------------------------------------------------------------

compare_rc=0
compare_note=""
if build_tool "$ROOT/scripts/device/compare-screens.swift" "$BIN/compare-screens" "$RUN/build-compare.log"; then
    compare_args=(--run "$RUN/screens" --baseline "$BASELINE"
        --expectations "$ROOT/scripts/device/expectations.json" --report "$RUN/compare.md"
        --min-checkpoints 1)
    if $accept; then
        mkdir -p -- "$BASELINE"
        compare_args+=(--accept)
        ! $force_accept || compare_args+=(--force)
    fi
    "$BIN/compare-screens" "${compare_args[@]}" >"$RUN/compare.log" 2>&1 || compare_rc=$?
else
    compare_rc=2
    compare_note="compare-screens could not be built (see ${RUN#"$ROOT"/}/build-compare.log)"
fi

# --- report ----------------------------------------------------------------------------

{
    printf '# Device check %s\n\n' "$timestamp"
    printf -- '- Device: %s (%s), %s %s\n' "$model" "${product:-unknown identifier}" "$platform" "$os_version"
    printf -- '- Suite: %s (ran %s)\n' "$suite" "$suites"
    [[ -z "$not_run" ]] || printf -- '- NOT RUN: %s\n' "$not_run"
    if ((xc_rc == 0)); then
        printf -- '- xcodebuild: PASS\n'
    else
        printf -- '- xcodebuild: FAIL (exit %d)\n' "$xc_rc"
    fi
    printf -- '- Tests: %s\n' "$tests_line"
    if [[ -n "$gate_failures" ]]; then
        printf -- '- Gate: FAIL (%s)\n' "$gate_failures"
    else
        printf -- '- Gate: PASS\n'
    fi
    printf -- '- Person steps: %s\n' "$person_steps"
    printf -- '- Screenshots exported: %s\n' "$screens_exported"
    printf -- '- Recording: %s\n' "$recording"
    printf -- '- Accepted record: %s\n' "$accepted_line"
    printf -- '- PIR requests: %s\n' "$pir_line"
    ! $token_leak || printf -- '- Token: FAIL (token found in a log of the run)\n'
    printf -- '- Baseline: %s%s\n' "${BASELINE#"$ROOT"/}" "$($accept && printf ' (updated with --accept)')"
    printf -- '- Comparison exit: %d%s\n\n' "$compare_rc" "${compare_note:+ ($compare_note)}"
    if [[ -n "$GROUPS_WHY" ]]; then
        # shellcheck disable=SC2016 # The backticks are Markdown.
        printf '## Selected by\n\n```\n%s\n```\n\n' "$GROUPS_WHY"
    fi
    printf '## Comparison\n\n'
    if [[ -f "$RUN/compare.md" ]]; then
        cat -- "$RUN/compare.md"
    else
        printf 'No comparison report.\n'
    fi
} >"$RUN/report.md"

# The report keeps no device identifier, even if a tool echoed it.
for file in "$RUN/report.md" "$RUN/compare.md"; do
    [[ -f "$file" ]] || continue
    sed "s/$device/<device>/g" "$file" >"$scratch/redacted" && cat -- "$scratch/redacted" >"$file"
done

printf 'Report: %s\n' "${RUN#"$ROOT"/}/report.md"
[[ -z "$not_run" ]] || printf 'NOT RUN: %s\n' "$not_run" >&2
[[ -z "$gate_failures" ]] || printf 'FAIL: %s\n' "$gate_failures" >&2
if ((xc_rc != 0)) || ((compare_rc != 0)) || [[ -n "$gate_failures$not_run" ]] || $token_leak; then
    exit 1
fi
