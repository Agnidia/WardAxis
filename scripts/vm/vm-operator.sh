#!/bin/bash
# Takes one System Settings, macOS prompt or Safari step in the test VM, or answers what its
# screen shows, so run-recorded.sh --auto needs no person (ADR 0039 D7). It reads the UTM window
# with screen-text and clicks with Orca. Runs on the development Mac, never in the VM.
#
# Usage: vm-operator.sh ACTION [HOST]
#        vm-operator.sh --self-test
#   approve-filter, approve-dns     approve the extension from its macOS prompt
#   enable-filter, disable-filter   turn the extension on or off in Login Items & Extensions
#   allow                           choose Allow in the macOS prompt, when it shows
#   confirm-removal                 confirm the removal of an extension, when macOS asks
#   filter-off                      turn the filter off under Network, Filters & Proxies
#   safari-on, safari-off           turn the WardAxis extension on or off in Safari's settings
#   see-approval-pane               is the extension listed in Login Items & Extensions?
#   see-filter, see-dns             is it listed as enabled under Filters & Proxies?
#   see-no-filter                   does Network list no filter?
#   see-blocked HOST                does Safari say that a content blocker blocked HOST?
#   see-loaded HOST                 does Safari show the page of HOST?
#
# Exit: 0 done, or yes; 1 not done, or no; 2 bad input or a missing prerequisite; 3 the VM refused
# the password, or there is none to type: do not call again in this run.
#
# Trust boundary: the VM's screen is untrusted. Its text is only compared with fixed strings, and
# the outcome is always one of the fixed clicks below, inside the UTM window titled macOS. The
# password of the VM test account comes from the Keychain of this Mac (service wardaxis-vm-test).
# It is typed only while the VM shows the system extension password dialog, only into that window,
# once per dialog, and is never printed. A fake dialog in the VM could get it; it protects nothing
# outside that VM (docs/TEST-DEVICES.md).

set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
readonly ROOT
# shellcheck source-path=SCRIPTDIR source=../lib/host.sh
source "$ROOT/scripts/lib/host.sh"
readonly BIN="$ROOT/.device-checks/bin"

# decide ACTION [HOST]: reads the lines of screen-text and prints the next move, one of
#   click X Y           last X Y (the click that ends the action)
#   switch X Y on|off [NX NY]   click X Y unless it is in that state; then NX NY ends the action
#   scroll X Y          password          done          yes          no          wait
# Pure, so the self-test covers it with the texts of recorded runs. The offsets from a text to its
# switch or button are measured on macOS 27.2 at the window sizes System Settings and Safari open with.
decide() {
    awk -F'\t' -v action="$1" -v host="${2:-}" '
        function cx(i) { return left[i] + width[i] / 2 }
        function cy(i) { return top[i] + height[i] / 2 }
        # The n-th text equal to, starting with or containing `wanted`; 0 when there is none.
        function equal(wanted,  i) { for (i = 1; i <= count; i++) if (text[i] == wanted) return i; return 0 }
        function starts(wanted,  i) { for (i = 1; i <= count; i++) if (index(text[i], wanted) == 1) return i; return 0 }
        function has(wanted,  i) { for (i = 1; i <= count; i++) if (index(text[i], wanted)) return i; return 0 }
        # The first text that ends with `wanted` on the row of text r and right of it.
        function on_row(r, wanted,  i, d) {
            for (i = 1; i <= count; i++) {
                d = cy(i) - cy(r)
                if (left[i] > left[r] && d < 0.012 && d > -0.012 && text[i] ~ (wanted "$")) return i
            }
            return 0
        }
        function out(move) { print move; decided = 1; exit }
        function click(i) { out(sprintf("click %.4f %.4f", cx(i), cy(i))) }

        # The pane and page titles sit in the title bar of the front window.
        function titled(wanted,  i) {
            for (i = 1; i <= count; i++) if (text[i] == wanted && top[i] > 0.09 && top[i] < 0.125) return i
            return 0
        }
        # The row of the extension in the category list of Login Items & Extensions.
        function pane_row(  i, j) {
            for (i = 1; i <= count; i++) {
                if (text[i] != "Network Extensions" || top[i] < 0.15 || top[i] > 0.82) continue
                for (j = 1; j <= count; j++)
                    if (text[j] == component && top[j] > top[i] && top[j] - top[i] < 0.035) return i
            }
            return 0
        }
        function password_dialog() {
            if (has("Enter your password to continue") && has("System Extension.") && has("is trying to") && equal("Password")) out("password")
        }
        function allow_prompt() {
            if ((has("Would Like to Filter") || has("Would Like to Add")) && equal("Allow")) click(equal("Allow"))
        }
        # The sheet that lists the network extensions, each with a switch; its Done button ends the action.
        function sheet(wanted,  row, end) {
            end = equal("Done")
            row = equal(component)
            if (!has("Network extensions extend core") || !end || !row) return
            out(sprintf("switch %.4f %.4f %s %.4f %.4f", cx(end) - 0.0185, top[row] + 0.005, wanted, cx(end), cy(end)))
        }
        function pane(wanted,  title, row) {
            title = titled("Login Items")
            if (!title) return
            row = pane_row()
            if (!row) out(sprintf("scroll %.4f %.4f", left[title] + 0.12, 0.53))
            if (wanted == "see") out("yes")
            out(sprintf("click %.4f %.4f", left[title] + 0.293, top[row] + 0.019))
        }
        # Network shows a Filters row only while a filter or proxy is saved; it opens the list.
        function listed(kind,  row) {
            if (titled("Network") && equal("Ethernet") && equal("Filters")) click(equal("Filters"))
            if (!titled("Filters") || !has("Filters & Proxies")) return 0
            for (row = 1; row <= count; row++)
                if (text[row] == "WardAxis" && on_row(row, kind "( .)?")) return row
            return 0
        }
        function safari(wanted,  title, row, i) {
            if (equal("Turn On") && wanted == "on") click(equal("Turn On"))
            title = titled("Extensions")
            if (title && equal("Add Extensions") && equal("Installed")) {
                for (row = 1; row <= count; row++)
                    if (text[row] == "WardAxis" && top[row] > top[equal("Installed")])
                        # The red button closes the window, which would cover the page of the next step.
                        out(sprintf("switch %.4f %.4f %s %.4f %.4f", left[row] - 0.036, cy(row), wanted, left[title] - 0.285, 0.103))
                return
            }
            for (i = 1; i <= count; i++)
                if (text[i] == "Extensions" && top[i] > 0.15 && top[i] < 0.19 && equal("Add Extensions") == 0 && equal("Advanced")) click(i)
            for (i = 1; i <= count; i++)
                if (text[i] ~ /^Settings(\.\.\.|…)$/ && has("About Safari")) click(i)
            for (i = 1; i <= count; i++)
                if (index(text[i], "Safari") == 1 && top[i] < 0.07 && left[i] < 0.06) out(sprintf("click %.4f %.4f", left[i] + 0.015, cy(i)))
        }
        function shows_host(  i) {
            for (i = 1; i <= count; i++) if (text[i] == host && top[i] > 0.09 && top[i] < 0.13) return 1
            return 0
        }

        NF == 5 { count++; left[count] = $1; top[count] = $2; width[count] = $3; height[count] = $4; text[count] = $5 }

        END {
            if (decided) exit
            component = (action == "approve-dns") ? "WardAxis DNS Proxy" : "WardAxis Network Filter"
            if (action ~ /^(approve|enable|disable)-|^allow$|^confirm-removal$/) password_dialog()
            if (action ~ /^approve-/) {
                if (has("would like to use a") && equal("Open System Settings")) click(equal("Open System Settings"))
                sheet("on")
            } else if (action == "enable-filter") {
                sheet("on"); pane("open")
            } else if (action == "disable-filter") {
                if (has("Note: Disabling the system") && equal("OK")) click(equal("OK"))
                sheet("off"); pane("open")
            } else if (action == "see-approval-pane") {
                pane("see")
            } else if (action == "allow") {
                allow_prompt()
            } else if (action == "filter-off") {
                row = listed("Content Filter")
                item = equal("Disabled")
                if (row && item) { if (on_row(row, "Enabled")) click(item); if (on_row(row, "Disabled")) out("done") }
                if (row && on_row(row, "Enabled")) click(on_row(row, "Enabled"))
            } else if (action == "see-filter" || action == "see-dns") {
                row = listed(action == "see-dns" ? "DNS Proxy" : "Content Filter")
                if (row && on_row(row, "Enabled")) out("yes")
            } else if (action == "see-no-filter") {
                if (titled("Network") && equal("Ethernet") && equal("Firewall") && !equal("Filters")) out("yes")
            } else if (action == "safari-on" || action == "safari-off") {
                safari(action == "safari-on" ? "on" : "off")
            } else if (action == "see-blocked") {
                if (shows_host() && has("blocked by a content")) out("yes")
                if (shows_host() && has("for use in documentation examples")) out("no")
            } else if (action == "see-loaded") {
                if (shows_host() && has("for use in documentation examples")) out("yes")
                if (shows_host() && has("t Open the Page")) out("no")
            }
            print "wait"
        }'
}

orca_vm() {
    local command="$1"
    shift
    orca computer "$command" --app "$UTM_APP" --window-id "$win" "$@" --restore-window --no-screenshot >/dev/null
}

# at FRACTION SIZE: the point, or a failure outside the window: a dialog near its edge can put a
# measured offset beyond it, where another window of the Mac may be.
at() { awk -v f="$1" -v size="$2" 'BEGIN { if (f <= 0 || f >= 1) exit 1; printf "%d", f * size }'; }
# pointer COMMAND X Y [OPTION...]
pointer() {
    local command="$1" x y
    if ! x="$(at "$2" "$win_width")" || ! y="$(at "$3" "$win_height")"; then
        printf 'note  the control is outside the VM window\n' >&2
        return 1
    fi
    orca_vm "$command" --x "$x" --y "$y" "${@:4}"
}
click() { pointer click "$1" "$2"; }

vm_password() {
    security find-generic-password -s "$VM_PASSWORD_SERVICE" -w 2>/dev/null || true
}

# Only unshifted characters reach the VM, one key press each.
type_password() {
    local password i
    password="$(vm_password)"
    [[ "$password" =~ ^[a-z0-9]{1,64}$ ]] || die "no usable VM password in the Keychain; run scripts/preflight.sh vm --auto" 3
    for ((i = 0; i < ${#password}; i++)); do
        orca_vm press-key --key "${password:i:1}"
        sleep 0.1
    done
    orca_vm press-key --key Return
}

run_action() {
    local action="$1" host="${2:-}" limit=60 idle=0 decision last="" last_at=-60 idle_since=$SECONDS
    local deadline passwords=0 scrolls=0 no_since="" tool win win_width win_height scratch
    for tool in orca screencapture swiftc; do
        command -v "$tool" >/dev/null || die "$tool not found"
    done
    umask 077
    scratch="$(mktemp -d)"
    # shellcheck disable=SC2064 # The path is fixed now.
    trap "rm -rf -- '$scratch'" EXIT
    mkdir -p -- "$BIN"
    build_tool "$ROOT/scripts/vm/screen-text.swift" "$BIN/screen-text" "$scratch/build.log" || die "screen-text could not be built"

    # macOS does not always ask. The step after each of these actions checks the resulting state,
    # so a prompt that never shows ends the action, not the check.
    case "$action" in
        allow | confirm-removal) idle=8 ;;
        approve-*) idle=15 ;;
        see-*) limit=30 ;;
    esac
    deadline=$((SECONDS + limit))
    while ((SECONDS < deadline)); do
        read -r win win_width win_height <<<"$(vm_window)" || true
        [[ -n "${win_height:-}" ]] || die "no UTM window titled macOS"
        screencapture -x -o "-l$win" "$scratch/screen.png" 2>/dev/null || die "the VM window could not be captured"
        "$BIN/screen-text" lines "$scratch/screen.png" >"$scratch/lines" || die "the VM window could not be read"
        decision="$(decide "$action" "$host" <"$scratch/lines")"

        if [[ "$decision" == wait ]]; then
            ((idle == 0 || SECONDS - idle_since < idle)) || return 0
            sleep 0.7
            continue
        fi
        idle_since=$SECONDS
        # A click needs a moment to show, and the same switch clicked twice is back where it was.
        if [[ "$decision" == "$last" && "$decision" != scroll* ]] && ((SECONDS - last_at < 6)); then
            sleep 0.7
            continue
        fi
        local kind x y wanted next_x next_y state
        read -r kind x y wanted next_x next_y <<<"$decision"
        case "$kind" in
            done | yes) return 0 ;;
            no)
                # The page of the step before can still show for a moment.
                [[ -n "$no_since" ]] || no_since=$SECONDS
                ((SECONDS - no_since < 8)) || return 1
                sleep 0.7
                continue
                ;;
            click) click "$x" "$y" || return 1 ;;
            switch)
                state=off
                ! "$BIN/screen-text" blue "$scratch/screen.png" "$x" "$y" || state=on
                if [[ "$state" == "$wanted" ]]; then
                    click "$next_x" "$next_y" || return 1
                    return 0
                fi
                click "$x" "$y" || return 1
                ;;
            scroll)
                ((++scrolls <= 12)) || return 1
                # Scrolling in the VM is reversed.
                pointer scroll "$x" "$y" --direction up --pages 2 || return 1
                ;;
            password)
                # Asked again: the password was refused. Do not try until the account locks.
                ((++passwords <= 1)) || die "the VM refused the password from the Keychain" 3
                type_password
                ;;
        esac
        last="$decision"
        last_at=$SECONDS
        sleep 1
    done
    return 1
}

# The texts below come from the recording of a VM run on macOS 27.2 (UI texts only).
self_test() {
    local failures=0 got
    # expect "NAME" EXPECTED ACTION [HOST] <<<lines; EXPECTED is a prefix of the decision.
    expect() {
        got="$(tr '|' '\t' | decide "$3" "${4:-}")"
        [[ "$got" == "$2"* ]] || {
            printf 'FAIL  %s: got %s, expected %s\n' "$1" "$got" "$2"
            failures=$((failures + 1))
        }
    }
    local prompt='.4157|.3207|.1555|.02|"WardAxis" would like to use a
.4913|.5136|.0174|.02|OK
.4477|.5578|.1061|.02|Open System Settings'
    local list='.6743|.1102|.0656|.02|Login Items
.5814|.1951|.0959|.02|Network Extensions
.5814|.2198|.2718|.02|Network extensions extend core networking features on your Mac.
.5814|.3158|.0466|.02|WardAxis
.5814|.3380|.1017|.02|WardAxis Network Filter
.8386|.7208|.0277|.02|Done'
    local password='.4172|.2961|.1541|.02|System Extensions is trying to
.4172|.3185|.1410|.02|modify a System Extension.
.4172|.3457|.1541|.02|Enter your password to continue
.4142|.4736|.0481|.02|Password
.4913|.5333|.0174|.02|OK'
    local pane='.6729|.1107|.0670|.02|Login Items
.6583|.2838|.1093|.02|File System Extensions
.6570|.4270|.0959|.02|Network Extensions
.6570|.4494|.1017|.02|WardAxis Network Filter'
    local allow='.4157|.3207|.1599|.02|"WardAxis" Would Like to Filter
.5189|.4494|.0552|.02|Don'\''t Allow
.4404|.4494|.0276|.02|Allow'
    local network='.6730|.1110|.0509|.02|Network
.6526|.1852|.0451|.02|Ethernet
.6526|.2667|.0392|.02|Firewall'
    local filters='.7282|.2170|.0393|.02|Enabled
.6730|.1111|.0378|.02|Filters
.6250|.1726|.0814|.02|Filters & Proxies
.6468|.2741|.0480|.02|WardAxis
.7485|.2741|.0654|.02|Content Filter
.8924|.2765|.0392|.02|Enabled'
    local settings='.0407|.0543|.0654|.02|Safari File
.6439|.0961|.0582|.02|Extensions
.8299|.1679|.0465|.02|Extensions
.4142|.2469|.0770|.02|Add Extensions
.3735|.3160|.0392|.02|Installed
.4142|.3531|.0480|.02|WardAxis'
    local menu='.0407|.0543|.0349|.02|Safari
.0422|.1009|.0596|.02|About Safari
.0563|.1757|.0517|.02|Settings...
.0422|.2568|.1294|.02|Settings for This Website...'
    local blocked='.4549|.1111|.1047|.02|blocked.wardaxis.test
.3634|.3778|.2747|.02|Safari Can'\''t Open the Page
.3488|.4349|.3039|.02|Safari can'\''t open this page because it was blocked by a content'
    local loaded='.4767|.1111|.0610|.02|example.net
.3590|.3579|.2834|.02|This domain is for use in documentation examples'

    expect "extension prompt" "click 0.5" approve-filter <<<"$prompt"
    expect "extension prompt is no Allow prompt" wait allow <<<"$prompt"
    expect "switch in the sheet" "switch 0.8340 0.3430 on 0.8525" approve-filter <<<"$list"
    expect "another extension in the sheet" wait approve-dns <<<"$list"
    expect "password over the sheet" password approve-filter <<<"$password
$list"
    expect "password for a removal" password confirm-removal <<<"$password"
    expect "no password while looking" wait see-loaded example.net <<<"$password"
    expect "a page that only asks for a password" wait approve-filter <<<"${password/Enter your password to continue/Sign in}"
    expect "row in the pane" "click 0.9659 0.4460" disable-filter <<<"$pane"
    expect "pane lists the extension" yes see-approval-pane <<<"$pane"
    expect "row not in view" scroll enable-filter <<<"$(head -n 2 <<<"$pane")"
    expect "Allow, not Don't Allow" "click 0.4542" allow <<<"$allow"
    expect "Network opens the filter list" "click 0.6" see-filter <<<"${network/Firewall/Filters}"
    expect "no filter saved" yes see-no-filter <<<"$network"
    expect "a page still loading" wait see-no-filter <<<"$(head -n 1 <<<"$network")"
    expect "a saved filter" wait see-no-filter <<<"$network
.6526|.3|.0320|.02|Filters"
    expect "filter enabled" yes see-filter <<<"$filters"
    expect "a filter is no DNS proxy" wait see-dns <<<"$filters"
    expect "status menu of the row, not the app behind" "click 0.9120" filter-off <<<"$filters"
    expect "Disabled in the open menu" "click 0.9186 0.3161" filter-off <<<"$filters
.8968|.3061|.0436|.02|Disabled"
    expect "filter is off" "done" filter-off <<<"${filters/.8924|.2765|.0392|.02|Enabled/.8924|.2765|.0392|.02|Disabled}"
    expect "a disabled filter is not enabled" wait see-filter <<<"${filters/.8924|.2765|.0392|.02|Enabled/.8924|.2765|.0392|.02|Disabled}"
    expect "Safari menu" "click 0.0557" safari-on <<<"$(head -n 1 <<<"$settings")"
    expect "Settings in the Safari menu" "click 0.0" safari-on <<<"$menu"
    expect "extension checkbox" "switch 0.3782 0.3631 off 0.3589" safari-off <<<"$settings"
    expect "blocked page" yes see-blocked blocked.wardaxis.test <<<"$blocked"
    expect "blocked page of another host" wait see-blocked example.net <<<"$blocked"
    expect "a blocked page did not load" no see-loaded blocked.wardaxis.test <<<"$blocked"
    expect "loaded page" yes see-loaded example.net <<<"$loaded"
    expect "a loaded page is not blocked" no see-blocked example.net <<<"$loaded"
    # outside NAME X Y: the point must be refused, because it is outside the window.
    outside() {
        if (win_width=1280 win_height=753; orca_vm() { :; }; pointer click "$2" "$3") 2>/dev/null; then
            printf 'FAIL  %s: clicked outside the window\n' "$1"
            failures=$((failures + 1))
        fi
    }
    expect "pane at the right edge" "click 1.0430" disable-filter <<<"${pane/.6729|.1107/.75|.1107}"
    outside "right of the window" 1.0430 0.4460
    outside "left of the window" -0.0260 0.3631
    outside "above the window" 0.5 -0.1
    expect "empty screen" wait safari-on <<<""
    ((failures == 0)) || return 1
    echo "self-test passed"
}

case "${1:-}" in
    --self-test) self_test ;;
    see-blocked | see-loaded)
        (($# == 2)) || die "$1 needs a host"
        [[ "$2" =~ ^[a-z0-9.-]{1,64}$ ]] || die "bad host"
        run_action "$1" "$2"
        ;;
    approve-filter | approve-dns | enable-filter | disable-filter | allow | confirm-removal | filter-off \
        | safari-on | safari-off | see-approval-pane | see-filter | see-dns | see-no-filter)
        (($# == 1)) || die "$1 takes no argument"
        run_action "$1"
        ;;
    *)
        sed -n '6,19p' "$0" >&2
        exit 2
        ;;
esac
