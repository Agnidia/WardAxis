#!/bin/bash
# Guides the system extension and filter configuration checks in the macOS test VM
# (docs/TEST-DEVICES.md, steps 4 to 10, with the curl and live update checks of step 8 and
# the DNS checks, domain policy, upstream resolver and failover of step 10), and the Safari rule
# update check. Each step starts on Return.
# With Accessibility (wardaxis-ax, enable-ssh.sh) the script takes the in-app
# actions and reads the app's rows itself; without it, it asks the tester to. It always
# asks the tester for System Settings, macOS prompts and passwords, checks what it can
# read from the shell, and ends with a summary; exits 1 when any step failed.
# Runs inside the VM after install-build.sh, from the folder that holds the other
# scripts, in Terminal or over ssh from the Mac (vm-ssh.sh). It changes no setting
# itself, and deletes only the Safari extension's own data; it presses only WardAxis controls, as the tester would, and brings WardAxis,
# Safari or a System Settings pane to the front.
#
# Usage: run-checks.sh [--from STEP] [--only GROUP[,GROUP...]] [--auto]
#   --from STEP   Start at step STEP (1 to 22), for example after a restart.
#   --only GROUP  Run these groups only: network-filter (steps 1 to 13), dns (14 to 17),
#                 safari (18 to 21). Each group sets up what it needs and removes it at its
#                 end. Logs (22) always runs. The step numbers do not change.
#   --auto        Ask no person. For each step in System Settings, a macOS prompt or Safari, print
#                 `OPERATOR NUMBER ACTION` and wait for `NUMBER ok` or `NUMBER no` from
#                 vm-operator.sh on the Mac (run-recorded.sh --auto). A step that nobody takes is
#                 a FAIL. Needs Accessibility (enable-ssh.sh).

set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
STARTED="$(date '+%Y-%m-%d %H:%M:%S')"
readonly DIR STARTED

usage() { sed -n '15,23p' "$0" >&2; exit 2; }

from=1
only="network-filter,dns,safari"
auto=false
while (($#)); do
    case "$1" in
        --auto) auto=true; shift; continue ;;
        --from) [[ "${2:-}" =~ ^[0-9]{1,3}$ ]] || usage; from="$2" ;;
        --only) [[ "${2:-}" =~ ^(network-filter|dns|safari)(,(network-filter|dns|safari))*$ ]] || usage; only="$2" ;;
        *) usage ;;
    esac
    shift 2
done
readonly from only auto

for script in lib.sh check-state.sh watch-cpu.sh check-logs.sh; do
    [[ -f "$DIR/$script" ]] || { echo "FAIL: $DIR/$script is missing" >&2; exit 1; }
done
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"
require_vm

results=()
step_number=0
# The group of the steps that follow; `always` is not subject to --only.
group="always"

# show WHERE: brings the window the tester acts in to the front, so nobody has to find it.
# WHERE is app (WardAxis), app:TAB (WardAxis on TAB, a raw value of AppCoordinator.Tab; only
# when WardAxis is not running yet, as a running app keeps its tab), login-items (Login
# Items & Extensions), network (Network, which holds Filters & Proxies) or a URL for Safari.
# Only opens a window; changes no setting.
show() {
    case "$1" in
        app) open -a /Applications/WardAxis.app ;;
        app:*) open -a /Applications/WardAxis.app --args -WardAxisInitialTab "${1#app:}" ;;
        login-items) open "x-apple.systempreferences:com.apple.LoginItems-Settings.extension" ;;
        network) open "x-apple.systempreferences:com.apple.Network-Settings.extension" ;;
        https://*) open -a Safari "$1" ;;
        *) return 1 ;;
    esac
}

# step "title" "what to do" [WHERE]; returns 1 when --from or --only leaves the step out.
# With WHERE, shows that window (see show) once the instructions are printed.
step() {
    step_number=$((step_number + 1))
    ((step_number >= from)) || return 1
    [[ "$group" == always || ",$only," == *",$group,"* ]] || return 1
    printf '\n\033[1m%s. %s\033[0m\n%s\n' "$step_number" "$1" "$2"
    [[ -n "${3:-}" ]] && show "$3"
    $auto && return 0
    ask "Press Return to start (s to skip) " answer
    [[ "$answer" == "s" ]] && { record "skip" "$1"; return 1; }
    return 0
}

# ask PROMPT VAR: read -p prints its prompt only to a terminal; vm-ssh.sh feeds answers
# through a pipe, so the prompt is printed here instead.
ask() {
    printf '%s' "$1"
    IFS= read -r "$2"
}

# The host (scripts/vm/run-recorded.sh) screenshots the VM window when it reads a CHECKPOINT
# line, and takes results.txt as this run's only when the run reached its summary, so both
# files start empty. The files hold step titles and pass or fail only.
readonly CHECK_DIR="$HOME/wardaxis-checks"
mkdir -p "$CHECK_DIR" && chmod 700 "$CHECK_DIR"
rm -f "$CHECK_DIR/results.txt"
: >"$CHECK_DIR/checkpoints.txt"

checkpoint_slug() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' \
        | cut -c1-40 | sed -E 's/-+$//'
}

# The leading newline puts the line at the start of a line after a prompt that has none, so
# the host's line parser sees it. The slug drops the parenthesised part of a title: it holds
# pids, timings and exit codes that differ per run, and the slug names the baseline file.
record() {
    results+=("$(printf '%-5s %s. %s' "$1" "$step_number" "$2")")
    local line
    line="$(printf 'CHECKPOINT %02d-%s %s' "$step_number" "$(checkpoint_slug "${2%% (*}")" "$1")"
    printf '\n%s\n' "$line"
    printf '%s\n' "$line" >>"$CHECK_DIR/checkpoints.txt"
}

# operate ACTION [HOST]: asks vm-operator.sh on the Mac for one action; true when it answers ok. The
# number ties an answer to its question, so a late one cannot count for the next.
operator_request=0
readonly OPERATOR_SECONDS=150
operate() {
    local reply deadline=$((SECONDS + OPERATOR_SECONDS))
    operator_request=$((operator_request + 1))
    printf '\nOPERATOR %s %s\n' "$operator_request" "$*"
    while ((SECONDS < deadline)); do
        IFS= read -r -t $((deadline - SECONDS)) reply || return 1
        case "$reply" in
            "$operator_request ok") return 0 ;;
            "$operator_request no") return 1 ;;
        esac
    done
    return 1
}

# confirm "question" "title" ACTION [HOST]: asks the tester about what only the screen shows, or
# with --auto the operator.
confirm() {
    local answer
    if $auto; then
        printf '%s\n' "$1"
        if operate "${@:3}"; then record "pass" "$2"; else record "FAIL" "$2"; fi
        return
    fi
    ask "$1 [y/n] " answer
    if [[ "$answer" == "y" ]]; then record "pass" "$2"; else record "FAIL" "$2"; fi
}

# relaunch_with_demo_policy TAB [arguments]: reopens WardAxis on TAB with a DEBUG demo policy,
# so nobody has to type the launch arguments or pick the tab. The default is the demo deny
# policy. The tab saves the policy as it loads.
relaunch_with_demo_policy() {
    local tab="$1"
    shift
    pkill -x WardAxis 2>/dev/null || true
    wait_for_app_exit
    (($#)) || set -- -WardAxisDemoFilterPolicy
    open -a /Applications/WardAxis.app --args -WardAxisInitialTab "$tab" "$@"
}

# reopen_app TAB: reopens WardAxis on TAB with no demo policy, to reach a tab of a running app.
reopen_app() {
    pkill -x WardAxis 2>/dev/null || true
    wait_for_app_exit
    open -a /Applications/WardAxis.app --args -WardAxisInitialTab "$1"
}

# In-app automation: when this session may use Accessibility (enable-ssh.sh), wardaxis-ax
# presses the app's controls and reads its rows by accessibility identifier; otherwise the
# tester does and answers. System Settings, macOS prompts and passwords stay with the
# tester either way: macOS lets no script approve a system extension.
# A locked screen hides every window from Accessibility and stops the in-app steps, so
# the display stays awake while the checks run; caffeinate ends with this script.
caffeinate -d -i -w $$ &

AX="$DIR/wardaxis-ax"
ax_ready=false
if [[ -x "$AX" ]] && "$AX" check; then ax_ready=true; fi
readonly AX ax_ready
if $auto && ! $ax_ready; then
    fail "--auto needs Accessibility for this session (enable-ssh.sh)"
elif $auto; then
    printf 'In-app steps run through Accessibility, the others through vm-operator.sh on the Mac.\n'
elif $ax_ready; then
    printf 'In-app steps run through Accessibility; the script asks only for System Settings and macOS prompts.\n'
else
    printf 'In-app steps are yours: this session may not use Accessibility (see enable-ssh.sh).\n'
fi

# act "instruction" AX-ARGUMENTS...: takes an in-app step with wardaxis-ax, else asks the
# tester to. A press that fails falls back to the tester too.
act() {
    local instruction="$1"
    shift
    if $ax_ready; then
        if "$AX" "$@"; then
            printf 'auto  %s\n' "$instruction"
            return 0
        fi
        printf 'The script could not do this itself.\n'
    fi
    manual "$instruction"
}

# consent_shown: waits up to 5 s for the WardAxis consent screen. A consent from an earlier run stays
# in the macOS app container until cleanup.sh deletes it, so the screen may not show (ADR 0041 D2).
consent_shown() {
    local _
    for _ in {1..10}; do
        "$AX" present consent.allowButton && return 0
        sleep 0.5
    done
    return 1
}

# allow_consent: answers the WardAxis consent screen with Allow, or records that it did not show.
allow_consent() {
    if $ax_ready; then
        if ! consent_shown; then
            printf 'auto  no consent screen: consent given in an earlier run\n'
            return 0
        fi
        if "$AX" press consent.allowButton; then
            printf 'auto  Allow on the consent screen\n'
            return 0
        fi
    fi
    manual "If WardAxis shows its consent screen, read it and choose Allow"
}

# manual "instruction" [ACTION]: a step only the tester can take, or with --auto the operator. With
# --auto a step without an action, or one that the operator cannot take, is a failed check: the
# checks after it would otherwise report on a state that nobody set.
manual() {
    if $auto; then
        printf '%s.\n' "$1"
        if (($# < 2)) || ! operate "$2"; then
            record "FAIL" "step not taken (${2:-no operator action}): $1"
        fi
        return
    fi
    printf '%s, then press Return.\n' "$1"
    read -r
}

# await_row ID TEXT "instruction": waits until the row ID reads TEXT, else asks the tester to.
await_row() {
    if $ax_ready && "$AX" wait "$1" "$2" 30; then return 0; fi
    manual "$3"
}

# see "question" "title" ID TEXT: passes when the row ID reads TEXT, else asks the tester.
see() {
    see_that "$1" "$2" "$AX" wait "$3" "$4"
}

# see_that "question" "title" COMMAND...: passes when COMMAND succeeds, else asks the tester.
see_that() {
    local question="$1" title="$2"
    shift 2
    if ! $ax_ready; then
        confirm "$question" "$title"
    elif "$@" >/dev/null; then
        record "pass" "$title"
    else
        record "FAIL" "$title"
    fi
}

# see_not "question" "title" COMMAND...: passes when COMMAND answers no (exit 1), else asks.
# Exit 3, element not found, is a failure, not a no.
see_not() {
    local question="$1" title="$2" status=0
    shift 2
    if ! $ax_ready; then
        confirm "$question" "$title"
        return
    fi
    "$@" >/dev/null || status=$?
    if [[ "$status" == 1 ]]; then record "pass" "$title"; else record "FAIL" "$title"; fi
}

readonly REFUSED_ERROR="The saved policy was refused as invalid"
denial_shown() {
    "$AX" wait networkFilter.approvalState "Not allowed" && "$AX" present networkFilter.recoverySteps \
        && "$AX" present networkFilter.openSettingsButton
}
# The Recovery section, Approval row included, leaves the tab once macOS allows the
# extension, so the check waits for it to go rather than for an "Allowed" text.
approval_cleared() {
    local tries=0
    while "$AX" present networkFilter.approvalState; do
        (( ++tries > 30 )) && return 1
        sleep 1
    done
    ! "$AX" present networkFilter.recoverySteps && ! "$AX" present networkFilter.openSettingsButton
}
refused_policy_shown() {
    "$AX" wait networkFilterDiagnostics.providerState "Running" \
        && "$AX" wait networkFilterDiagnostics.policy "None. Every flow is denied" \
        && "$AX" wait networkFilterDiagnostics.lastError "$REFUSED_ERROR" \
        && "$AX" present networkFilterDiagnostics.lastErrorTime
}
valid_policy_shown() {
    "$AX" wait-contains networkFilterDiagnostics.policy "Saved policy, revision" \
        && "$AX" wait networkFilterDiagnostics.lastError "$REFUSED_ERROR"
}
# The earlier error stays only while the same provider process runs.
listener_survives() {
    "$AX" wait networkFilterDiagnostics.providerState "Running" \
        && { [[ "$before" != "$after" ]] || "$AX" wait networkFilterDiagnostics.lastError "$REFUSED_ERROR"; }
}

# expect_curl_dropped "title": records whether the demo rule drops curl.
expect_curl_dropped() {
    # Control: nc is another binary, so the demo rule does not apply to it. When it
    # cannot connect, a curl failure says nothing about the filter.
    if ! nc -z -G 5 example.com 443 2>/dev/null; then
        record "FAIL" "$1 (control connection failed: no network)"
        return
    fi
    local curl_status=0
    curl -sS -o /dev/null --max-time 10 https://example.com 2>/dev/null || curl_status=$?
    # A dropped flow fails at connect (7), TLS handshake (35) or send/receive (55, 56);
    # any other result, success included, is not the rule at work.
    case "$curl_status" in
        7|35|55|56) record "pass" "$1" ;;
        *) record "FAIL" "$1 (curl exit $curl_status)" ;;
    esac
}

# provider_pid: the running NetworkFilter system extension. Matched by its executable
# path: the process name, its bundle ID, is longer than the 16 characters pgrep -x sees.
provider_pid() {
    local ext_id
    ext_id="$(defaults read "$WARDAXIS_DEST/Contents/Info" WANetworkFilterBundleIdentifier 2>/dev/null)" || return 1
    pgrep -f "/${ext_id}\.systemextension/Contents/MacOS/" | head -1
}

# dns_provider_pid: the running DNSProxy system extension, matched like provider_pid.
dns_provider_pid() {
    local ext_id
    ext_id="$(defaults read "$WARDAXIS_DEST/Contents/Info" WADNSProxyBundleIdentifier 2>/dev/null)" || return 1
    pgrep -f "/${ext_id}\.systemextension/Contents/MacOS/" | head -1
}

# first_resolver: the first nameserver of the default resolver, the address a lookup goes to.
first_resolver() {
    scutil --dns 2>/dev/null | awk '/nameserver\[0\]/ {print $3; exit}'
}

# lookup_answers [dig options]: true when dig gets an IPv4 answer for example.com.
lookup_answers() {
    grep -qE '^[0-9.]+$' <<<"$(dig "$@" +time=5 +tries=1 +short example.com A 2>/dev/null)"
}

# DENIED_NAME is the name the demo policy denies. `.test` is reserved, so every real resolver
# answers NXDOMAIN for it: the status alone cannot tell the proxy's answer from the resolver's.
# What can: only the proxy adds the Extended DNS Error 15 (Blocked) option (ADR 0033 D4). The
# authority section cannot: a public resolver adds the root SOA, but the UTM host resolver does not.
readonly DENIED_NAME="blocked.wardaxis.test"

# denied_reply [dig options]: the header and OPT lines dig reads for the denied name.
denied_reply() {
    dig "$@" +time=5 +tries=1 +noall +comments "$DENIED_NAME" A 2>/dev/null
}

# reply_status, reply_authority: the response status and the authority record count in a denied_reply.
reply_status() { sed -n 's/.*status: \([A-Z]*\).*/\1/p' <<<"$1" | head -1; }
reply_authority() { sed -n 's/.*AUTHORITY: \([0-9]*\).*/\1/p' <<<"$1" | head -1; }

# reply_is_forwarded reply: NXDOMAIN without EDE 15, so the resolver answered, not the proxy.
reply_is_forwarded() {
    [[ "$(reply_status "$1")" == NXDOMAIN ]] && ! grep -qE 'EDE: 15|OPT=15' <<<"$1"
}

# RESOLVER_ECHO answers TXT with the address of the resolver that asked Google's servers, so it
# shows where the proxy sent a lookup. Class IN, so the proxy admits it (ADR 0033 D1).
readonly RESOLVER_ECHO="o-o.myaddr.l.google.com"

# resolver_echo [dig options]: the resolver address in the RESOLVER_ECHO answer, or nothing. With
# EDNS Client Subnet, Google adds a second TXT string, which the address filter drops.
resolver_echo() {
    dig "$@" +time=5 +tries=1 +short TXT "$RESOLVER_ECHO" 2>/dev/null | tr -d '"' \
        | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$|^[0-9a-fA-F:]+:[0-9a-fA-F:]*$' | head -1
}

# is_cloudflare_egress address: true for the published Cloudflare ranges that 1.1.1.1 asks from
# (https://www.cloudflare.com/ips/). The configured resolver of the demo policy is 1.1.1.1.
is_cloudflare_egress() {
    grep -qiE '^(172\.(6[4-9]|7[01])\.|162\.15[89]\.|108\.162\.|104\.(1[6-9]|2[0-3])\.|2400:cb00:|2a06:98c[0-7]:)' <<<"$1"
}

# now_ms: milliseconds since the epoch, to time a lookup.
now_ms() {
    perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'
}

# DEAD_RESOLVER is TEST-NET-1: no host answers there. Some networks answer address lookups sent to any
# server themselves, this one included, so the lookups that must fail ask for TXT, and only after
# dead_resolver_is_silent.
readonly DEAD_RESOLVER="192.0.2.1"

# dead_resolver_is_silent: true when a direct TXT lookup to DEAD_RESOLVER gets no reply over UDP or TCP.
dead_resolver_is_silent() {
    local option
    for option in +notcp +tcp; do
        [[ -z "$(reply_status "$(dig @"$DEAD_RESOLVER" "$option" +time=2 +tries=1 +noall +comments TXT "$RESOLVER_ECHO" 2>/dev/null)")" ]] || return 1
    done
}

# timed_lookup_status [dig options]: sets LOOKUP_STATUS and LOOKUP_MS for a TXT lookup of RESOLVER_ECHO.
# +time=8 holds dig past the proxy's own 5 s limit, so the proxy's answer, not dig's timeout,
# ends the lookup.
timed_lookup_status() {
    local started reply
    started="$(now_ms)"
    reply="$(dig "$@" +time=8 +tries=1 +noall +comments TXT "$RESOLVER_ECHO" 2>/dev/null)"
    LOOKUP_MS=$(($(now_ms) - started))
    LOOKUP_STATUS="$(reply_status "$reply")"
}

# timed_resolver_echo [dig options]: sets LOOKUP_ECHO and LOOKUP_MS for a RESOLVER_ECHO lookup.
timed_resolver_echo() {
    local started
    started="$(now_ms)"
    LOOKUP_ECHO="$(resolver_echo "$@")"
    LOOKUP_MS=$(($(now_ms) - started))
}

# reply_is_blocked reply: NXDOMAIN with no authority record and EDE 15 (`EDE: 15` in dig 9.18 and
# later, `OPT=15` in older ones), so the proxy answered itself.
reply_is_blocked() {
    [[ "$(reply_status "$1")" == NXDOMAIN && "$(reply_authority "$1")" == 0 ]] && grep -qE 'EDE: 15|OPT=15' <<<"$1"
}

# wait_for_block [dig options]: true when the denied name is answered by the proxy within about 15
# seconds, which covers the provider taking up a policy that the app saved just before.
wait_for_block() {
    for _ in {1..15}; do
        reply_is_blocked "$(denied_reply "$@")" && return 0
        sleep 1
    done
    return 1
}

# summarize_reply reply: a one-line description for a failed check.
summarize_reply() {
    local ede=no
    grep -qE 'EDE: 15|OPT=15' <<<"$1" && ede=yes
    printf 'status %s, authority %s, EDE 15 %s' "$(reply_status "$1")" "$(reply_authority "$1")" "$ede"
}

# expect "title" args...: runs check-state.sh with expectations.
expect() {
    local title="$1"; shift
    if "$DIR/check-state.sh" "$@"; then record "pass" "$title"; else record "FAIL" "$title"; fi
}

group="network-filter"

if step "Activate the extension" "Turn on the network filter and approve its extension." app:networkFilter; then
    act "WardAxis -> Network Filter: select Turn On Network Filter" press networkFilter.enableButton
    if $ax_ready && consent_shown; then
        "$AX" press consent.notNowButton
        sleep 2
        if "$DIR/check-state.sh" --extension none --filter none >/dev/null; then record "pass" "Not Now on the consent screen activates nothing"; else record "FAIL" "Not Now on the consent screen activates nothing"; fi
        act "Select Turn On Network Filter again" press networkFilter.enableButton
    elif $ax_ready; then
        record "skip" "Not Now on the consent screen activates nothing (consent given in an earlier run; cleanup.sh resets it)"
    else
        manual "If WardAxis shows its consent screen, choose Not Now first, check that nothing else happens, then select Turn On Network Filter again"
    fi
    allow_consent
    manual "In the macOS prompt choose Open System Settings and turn on Network Extension under WardAxis Extensions (you type the password)" approve-filter
    expect "extension enabled, no filter saved" --extension enabled --filter none
fi

if step "Denied approval and recovery" "Turn the extension off in System Settings; WardAxis shows the recovery steps." login-items; then
    manual "In System Settings -> General -> Login Items & Extensions -> WardAxis Extensions (i), turn off Network Extension (sorted by category: Network Extensions (i), WardAxis Network Filter) and select Done (you type the password)" disable-filter
    expect "extension turned off in System Settings" --extension disabled --filter none
    reopen_app networkFilter
    await_row networkFilter.approvalState "Not allowed" "Wait until Network Filter shows"
    see_that "Does Approval read Not allowed, with numbered Recovery steps and an Open System Settings button?" "denial shows state and recovery steps" denial_shown
    # Closed first: the pane left open by the step above would pass for one that the button opened.
    pkill -x "System Settings" 2>/dev/null || true
    sleep 2
    act "Select Open System Settings" press networkFilter.openSettingsButton
    confirm "Did Login Items & Extensions open, with WardAxis Extensions (or, by category, Network Extensions) listed?" "link opens the approval pane" see-approval-pane
    manual "Turn Network Extension on again there (you type the password)" enable-filter
    expect "extension allowed again" --extension enabled --filter none
    show app
    see_that "Back in WardAxis, is the Recovery section gone?" "recovery clears after approval" approval_cleared
fi

if step "Filtering needs no second consent" "Turn on filtering; the consent given at activation covers it." app; then
    act "Turn on Filter Network Traffic" set networkFilter.filteringToggle on
    if $ax_ready; then
        sleep 1
        if "$AX" present consent.allowButton; then
            record "FAIL" "no second consent screen for filtering"
            "$AX" press consent.allowButton
        else
            record "pass" "no second consent screen for filtering"
        fi
    else
        confirm "Did filtering turn on without a second WardAxis consent screen?" "no second consent screen for filtering"
    fi
    manual "Choose Allow in the macOS prompt" allow
fi

if step "Turn on filtering" "Turn on filtering and allow it." app; then
    act "Turn on Filter Network Traffic" set networkFilter.filteringToggle on
    manual "Choose Allow if macOS asks" allow
    expect "filter configuration saved" --extension enabled --filter present
    see "Does Configuration read On?" "configuration reads On" networkFilter.filteringState "On"
    show network
    confirm "Does Network -> Filters & Proxies list WardAxis as enabled?" "filter listed in System Settings" see-filter
fi

if step "Audit baseline" "Leave filtering on. The script runs curl against https://example.com."; then
    if curl -sS -o /dev/null --max-time 10 https://example.com; then record "pass" "audit baseline allows curl"; else record "FAIL" "audit baseline allows curl"; fi
fi

if step "Live policy update" "Leave filtering on. The script reopens WardAxis on Network Filter with the demo deny policy."; then
    before="$(provider_pid)"
    relaunch_with_demo_policy networkFilter
    await_row networkFilter.filteringState "On" "Wait until Configuration reads On"
    expect_curl_dropped "running filter takes up the new policy"
    after="$(provider_pid)"
    if [[ -n "$before" && "$before" == "$after" ]]; then
        record "pass" "no provider restart (pid $after)"
    else
        record "FAIL" "no provider restart (pid ${before:-none} -> ${after:-none})"
    fi
    show https://example.com
    confirm "Does Safari still open https://example.com?" "other apps still allowed" see-loaded example.com
fi

if step "Deny rule after a restart" "Turn filtering off, reopen WardAxis with the demo deny policy (DEBUG builds only), turn filtering on again." app; then
    act "Turn Filter Network Traffic off" set networkFilter.filteringToggle off
    await_row networkFilter.filteringState "Off" "Wait until Configuration reads Off"
    relaunch_with_demo_policy networkFilter
    act "Turn Filter Network Traffic on" set networkFilter.filteringToggle on
    manual "Choose Allow if macOS asks" allow
    expect_curl_dropped "deny rule drops curl after a restart"
fi

if step "Provider diagnostics" "Leave filtering on. The script reopens WardAxis with a policy the provider refuses, then with the demo deny policy, and restarts filtering."; then
    relaunch_with_demo_policy networkFilter -WardAxisDemoRefusedFilterPolicy
    act "Open Diagnostics" press networkFilterDiagnostics.openButton
    act "Select Refresh" press networkFilterDiagnostics.refreshButton
    see_that "Does Diagnostics show State Running, Active policy 'None. Every flow is denied' and Last error '$REFUSED_ERROR' with a time?" "failed provider shows state and last error" refused_policy_shown
    printf 'The script now restores the demo deny policy and reopens WardAxis on Network Filter.\n'
    relaunch_with_demo_policy networkFilter
    act "Open Diagnostics" press networkFilterDiagnostics.openButton
    act "Select Refresh" press networkFilterDiagnostics.refreshButton
    see_that "Does Active policy now read 'Saved policy, revision ...', with the same Last error kept?" "valid policy replaces the refused one" valid_policy_shown
    before="$(provider_pid)"
    # Back to the tab root. The same revision again, so the provider keeps running as it is.
    relaunch_with_demo_policy networkFilter
    act "Turn Filter Network Traffic off" set networkFilter.filteringToggle off
    await_row networkFilter.filteringState "Off" "Wait until Configuration reads Off"
    act "Turn Filter Network Traffic on" set networkFilter.filteringToggle on
    manual "Choose Allow if macOS asks" allow
    act "Open Diagnostics" press networkFilterDiagnostics.openButton
    act "Select Refresh" press networkFilterDiagnostics.refreshButton
    after="$(provider_pid)"
    printf 'Provider pid before %s, after %s.\n' "${before:-none}" "${after:-none}"
    if [[ -n "$after" ]]; then record "pass" "provider still runs after off and on (pid $after)"; else record "FAIL" "provider still runs after off and on"; fi
    see_that "Does Diagnostics answer with State Running (not Unavailable), and still show the earlier Last error when the pid did not change?" "listener survives a filter restart" listener_survives
fi

if step "Relaunch" "Quit WardAxis and open it again on Network Filter." app; then
    act "Quit WardAxis (WardAxis -> Quit)" press-title "Quit WardAxis"
    wait_for_app_exit
    show app:networkFilter
    await_row networkFilter.filteringState "On" "Wait until Network Filter shows"
    expect "configuration survives a relaunch" --filter present
    see "Does Configuration still read On?" "on after a relaunch" networkFilter.filteringState "On"
fi

if step "No read loop" "Leave the Network Filter tab on screen and do not touch anything for the next minute." app; then
    if "$DIR/watch-cpu.sh" 60 5; then record "pass" "no read loop"; else record "FAIL" "no read loop"; fi
fi

if step "Change made in System Settings" "Turn the filter off in System Settings; WardAxis reads the change." network; then
    manual "In System Settings -> Network -> Filters & Proxies, turn the WardAxis filter off" filter-off
    show app
    see "Within a few seconds, does the tab read Off?" "outside change is read" networkFilter.filteringState "Off"
fi

# macOS asks only for a configuration it has not allowed yet; once one is saved, turning
# filtering on shows no prompt and there is no pending save to check.
if step "Save waits on the prompt" "Turn filtering on and leave the macOS prompt open." app \
    && { ! $ax_ready || "$AX" wait networkFilter.filteringState "Not configured" 2 2>/dev/null \
        || { record "skip" "no removal during a pending save (a configuration is already allowed, so macOS shows no prompt)"; false; }; }; then
    act "Turn on Filter Network Traffic" set networkFilter.filteringToggle on
    sleep 2
    see_not "Is Turn Off Network Filter disabled while the prompt is open?" "no removal during a pending save" "$AX" enabled networkFilter.disableButton
    manual "Now answer the macOS prompt (Allow)" allow
    expect "pending save completes after Allow" --extension enabled --filter present
fi

if step "Turn off the network filter" "Turn off the network filter; the configuration goes with the extension." app; then
    act "Choose Turn Off Network Filter; if macOS asks for approval, leave it waiting for now" press networkFilter.disableButton
    sleep 2
    see_not "While the removal waits (or once it ends), is Filter Network Traffic disabled?" "no enable during a pending removal" "$AX" enabled networkFilter.filteringToggle
    manual "Approve the removal if macOS asks" confirm-removal
    expect "configuration removed with the extension" --extension none --filter none
    show network
    confirm "Does Network -> Filters & Proxies list no WardAxis filter?" "filters list empty" see-no-filter
    show app
    act "In WardAxis open Network Filter -> Diagnostics" press networkFilterDiagnostics.openButton
    act "Select Refresh" press networkFilterDiagnostics.refreshButton
    see "Do the Filter extension rows read Unavailable, never Running?" "stopped provider reads Unavailable" networkFilterDiagnostics.providerState "Unavailable"
fi

group="dns"

if step "Turn on DNS protection" "Turn on DNS protection, approve its extension and allow DNS routing."; then
    reopen_app dnsProxy
    act "WardAxis -> DNS Protection: select Turn On DNS Protection" press dnsProxy.enableButton
    allow_consent
    manual "In the macOS prompt choose Open System Settings and turn on Network Extension under WardAxis Extensions (sorted by category: WardAxis DNS Proxy; you type the password)" approve-dns
    show app
    act "Turn on Send DNS lookups through WardAxis" set dnsProxy.routingToggle on
    manual "Choose Allow in the macOS prompt" allow
    expect "DNS extension enabled, DNS configuration saved" --component dns --extension enabled --filter present
    if [[ -n "$(dns_provider_pid)" ]]; then record "pass" "DNS provider running"; else record "FAIL" "DNS provider running"; fi
    # The proxied lookup: dig goes through the provider while the DNS configuration is on.
    if lookup_answers; then
        record "pass" "lookup is proxied and answered"
    else
        record "FAIL" "lookup is proxied and answered"
    fi
    if lookup_answers +tcp; then
        record "pass" "TCP lookup is proxied and answered"
    else
        record "FAIL" "TCP lookup is proxied and answered"
    fi
    # A datagram that is not a DNS message must be dropped by the provider, not by the
    # resolver: a real resolver ignores it too, so only the provider's log line proves it.
    resolver="$(first_resolver)"
    pid_before="$(dns_provider_pid)"
    if [[ -n "$resolver" ]]; then
        printf 'not-a-dns-message' | nc -u -w 3 "$resolver" 53 >/dev/null 2>&1 || true
        sleep 2
        dropped="$(log show --last 2m --style compact \
            --predicate "subsystem BEGINSWITH \"$(bundle_id_of "$WARDAXIS_DEST")\" AND category == \"dns\"" 2>/dev/null \
            | grep -c 'DNS message dropped: malformed' || true)"
        if [[ "$dropped" -gt 0 && -n "$pid_before" && "$(dns_provider_pid)" == "$pid_before" ]]; then
            record "pass" "malformed query dropped by the provider, which keeps running"
        else
            record "FAIL" "malformed query dropped by the provider, which keeps running (log lines $dropped)"
        fi
    else
        record "FAIL" "malformed query dropped (no resolver in scutil --dns)"
    fi
    show network
    confirm "Does System Settings -> Network -> Filters & Proxies list the WardAxis DNS proxy as enabled?" "DNS proxy listed" see-dns
    # Domain policy (ADR 0033): the app saves the demo deny policy into the DNS proxy
    # configuration, and the running provider takes it up without a restart. The denied
    # name is NXDOMAIN at every real resolver, so the checks read what only the proxy writes.
    before="$(denied_reply)"
    if reply_is_forwarded "$before"; then
        record "pass" "denied name is forwarded before the policy (resolver NXDOMAIN, no EDE 15)"
    else
        record "FAIL" "denied name is forwarded before the policy ($(summarize_reply "$before"))"
    fi
    dns_pid_before="$(dns_provider_pid)"
    relaunch_with_demo_policy dnsProxy
    await_row dnsProxy.routingState "On" "Wait until Routing reads On"
    blocked=false
    if wait_for_block; then
        blocked=true
        record "pass" "denied name answered by the proxy: NXDOMAIN, no authority record, EDE 15"
    else
        record "FAIL" "denied name answered by the proxy ($(summarize_reply "$(denied_reply)"))"
    fi
    if wait_for_block +tcp; then
        record "pass" "denied name answered by the proxy over TCP: NXDOMAIN, no authority record, EDE 15"
    else
        record "FAIL" "denied name answered by the proxy over TCP ($(summarize_reply "$(denied_reply +tcp)"))"
    fi
    if lookup_answers && lookup_answers +tcp; then
        record "pass" "other names still answer"
    else
        record "FAIL" "other names still answer"
    fi
    # The block line is logged at the info level, which log show leaves out without --info.
    blocked_lines="$(log show --last 10m --style compact --info \
        --predicate "subsystem BEGINSWITH \"$(bundle_id_of "$WARDAXIS_DEST")\" AND category == \"dns\"" 2>/dev/null \
        | grep -c 'DNS query blocked' || true)"
    if [[ "$blocked_lines" -gt 0 ]]; then
        record "pass" "DNS log carries the fixed 'DNS query blocked' line"
    else
        record "FAIL" "DNS log carries the fixed 'DNS query blocked' line"
    fi
    # An unchanged PID proves nothing on its own: a provider that never took up the policy keeps it too.
    dns_pid_after="$(dns_provider_pid)"
    if ! $blocked; then
        record "FAIL" "DNS provider took up the policy without a restart (policy not in force)"
    elif [[ -n "$dns_pid_before" && "$dns_pid_before" == "$dns_pid_after" ]]; then
        record "pass" "DNS provider took up the policy without a restart (pid $dns_pid_after)"
    else
        record "FAIL" "DNS provider took up the policy without a restart (pid ${dns_pid_before:-none} -> ${dns_pid_after:-none})"
    fi
fi

if step "Upstream resolver" "Leave DNS protection on. The script reopens WardAxis with the demo policy that names resolver 1.1.1.1 (revision 4) on DNS Protection."; then
    # The proxy sees only lookups sent to the system resolver, so a lookup addressed elsewhere
    # proves nothing. RESOLVER_ECHO shows which resolver asked: before the policy the one the
    # system names, after it 1.1.1.1 (ADR 0036 D3).
    echo_before="$(resolver_echo)"
    echo_direct="$(resolver_echo @1.1.1.1)"
    if [[ -n "$echo_before" ]] && ! is_cloudflare_egress "$echo_before" && is_cloudflare_egress "$echo_direct"; then
        record "pass" "control: lookups go to the system resolver ($echo_before), 1.1.1.1 asks from $echo_direct"
    else
        record "FAIL" "control: lookups go to the system resolver (through the proxy ${echo_before:-none}, direct to 1.1.1.1 ${echo_direct:-none})"
    fi
    dns_pid_before="$(dns_provider_pid)"
    relaunch_with_demo_policy dnsProxy -WardAxisDemoFilterPolicy -WardAxisDemoUpstreamResolver
    await_row dnsProxy.routingState "On" "Wait until Routing reads On"
    redirected=false
    for _ in {1..15}; do
        echo_after="$(resolver_echo)"
        is_cloudflare_egress "$echo_after" && { redirected=true; break; }
        sleep 1
    done
    if $redirected; then
        record "pass" "lookup to the system resolver is sent to the configured resolver ($echo_after)"
    else
        record "FAIL" "lookup to the system resolver is sent to the configured resolver (asked from ${echo_after:-none})"
    fi
    echo_tcp="$(resolver_echo +tcp)"
    if is_cloudflare_egress "$echo_tcp"; then
        record "pass" "TCP lookup is sent to the configured resolver ($echo_tcp)"
    else
        record "FAIL" "TCP lookup is sent to the configured resolver (asked from ${echo_tcp:-none})"
    fi
    if lookup_answers && lookup_answers +tcp; then
        record "pass" "other names answer through the configured resolver"
    else
        record "FAIL" "other names answer through the configured resolver"
    fi
    # The rules and the resolver come from one snapshot: the denied name stays blocked.
    if wait_for_block && wait_for_block +tcp; then
        record "pass" "denied name still answered by the proxy under the resolver policy"
    else
        record "FAIL" "denied name still answered by the proxy under the resolver policy ($(summarize_reply "$(denied_reply)"))"
    fi
    dns_pid_after="$(dns_provider_pid)"
    if ! $redirected; then
        record "FAIL" "DNS provider took up revision 4 without a restart (policy not in force)"
    elif [[ -n "$dns_pid_before" && "$dns_pid_before" == "$dns_pid_after" ]]; then
        record "pass" "DNS provider took up revision 4 without a restart (pid $dns_pid_after)"
    else
        record "FAIL" "DNS provider took up revision 4 without a restart (pid ${dns_pid_before:-none} -> ${dns_pid_after:-none})"
    fi
fi

if step "Resolver failover and timeout" "Leave DNS protection on. The script reopens WardAxis twice on DNS Protection: with a policy whose first resolver is unreachable and the second 1.1.1.1 (revision 5), then with only the unreachable resolver (revision 6)."; then
    # A try waits 2 s, a query 5 s in all (ADR 0037).
    # The failover answer is not cached under the first resolver's key, so every lookup tries the
    # first resolver again. Its try usually waits the full 2 s; a NAT that refuses 192.0.2.1 at once
    # (ICMP) fails it sooner, so the time is reported, not required.
    dns_pid_before="$(dns_provider_pid)"
    relaunch_with_demo_policy dnsProxy -WardAxisDemoFilterPolicy -WardAxisDemoFailoverResolver
    await_row dnsProxy.routingState "On" "Wait until Routing reads On"
    failed_over=false
    for _ in {1..15}; do
        timed_resolver_echo
        if is_cloudflare_egress "$LOOKUP_ECHO" && ((LOOKUP_MS < 5000)); then
            failed_over=true
            break
        fi
        sleep 1
    done
    if $failed_over; then
        record "pass" "lookup fails over to the second resolver within 5 s ($LOOKUP_ECHO after $LOOKUP_MS ms)"
    else
        record "FAIL" "lookup fails over to the second resolver within 5 s (asked from ${LOOKUP_ECHO:-none} after ${LOOKUP_MS:-?} ms)"
    fi
    timed_resolver_echo +tcp
    if is_cloudflare_egress "$LOOKUP_ECHO" && ((LOOKUP_MS < 5000)); then
        record "pass" "TCP lookup fails over to the second resolver within 5 s ($LOOKUP_ECHO after $LOOKUP_MS ms)"
    else
        record "FAIL" "TCP lookup fails over to the second resolver within 5 s (asked from ${LOOKUP_ECHO:-none} after ${LOOKUP_MS:-?} ms)"
    fi
    if lookup_answers && wait_for_block; then
        record "pass" "other names answer and the denied name stays blocked under failover"
    else
        record "FAIL" "other names answer and the denied name stays blocked under failover"
    fi
    relaunch_with_demo_policy dnsProxy -WardAxisDemoFilterPolicy -WardAxisDemoUnreachableResolver
    await_row dnsProxy.routingState "On" "Wait until Routing reads On"
    silent=false
    servfail=false
    if dead_resolver_is_silent; then silent=true; fi
    if $silent; then
        for _ in {1..15}; do
            timed_lookup_status
            [[ "$LOOKUP_STATUS" == SERVFAIL ]] && { servfail=true; break; }
            sleep 1
        done
        # The limit is 5 s; the half second is the clock and dig's start.
        if $servfail && ((LOOKUP_MS <= 5500)); then
            record "pass" "lookup with no reachable resolver gets SERVFAIL within 5 s ($LOOKUP_MS ms)"
        else
            record "FAIL" "lookup with no reachable resolver gets SERVFAIL within 5 s (status ${LOOKUP_STATUS:-none} after ${LOOKUP_MS:-?} ms)"
        fi
        timed_lookup_status +tcp
        if [[ "$LOOKUP_STATUS" == SERVFAIL ]] && ((LOOKUP_MS <= 5500)); then
            record "pass" "TCP lookup with no reachable resolver gets SERVFAIL within 5 s ($LOOKUP_MS ms)"
        else
            record "FAIL" "TCP lookup with no reachable resolver gets SERVFAIL within 5 s (status ${LOOKUP_STATUS:-none} after ${LOOKUP_MS:-?} ms)"
        fi
    else
        record "skip" "lookups with no reachable resolver get SERVFAIL (not testable here: the network answers for $DEAD_RESOLVER)"
    fi
    # A policy decision needs no resolver: the denied name is still answered by the proxy.
    if wait_for_block && wait_for_block +tcp; then
        record "pass" "denied name still answered by the proxy with no reachable resolver"
    else
        record "FAIL" "denied name still answered by the proxy with no reachable resolver ($(summarize_reply "$(denied_reply)"))"
    fi
    dns_pid_after="$(dns_provider_pid)"
    if ! $silent; then
        record "skip" "DNS provider took up revisions 5 and 6 without a restart (not testable here: the network answers for $DEAD_RESOLVER)"
    elif ! $failed_over || ! $servfail; then
        record "FAIL" "DNS provider took up revisions 5 and 6 without a restart (policy not in force)"
    elif [[ -n "$dns_pid_before" && "$dns_pid_before" == "$dns_pid_after" ]]; then
        record "pass" "DNS provider took up revisions 5 and 6 without a restart (pid $dns_pid_after)"
    else
        record "FAIL" "DNS provider took up revisions 5 and 6 without a restart (pid ${dns_pid_before:-none} -> ${dns_pid_after:-none})"
    fi
fi

if step "Turn off DNS protection" "Turn off DNS protection; the configuration goes with the extension." app; then
    act "WardAxis -> DNS Protection: select Turn Off DNS Protection" press dnsProxy.disableButton
    manual "Approve the removal if macOS asks" confirm-removal
    expect "DNS configuration removed with the extension" --component dns --extension none --filter none
    if lookup_answers; then
        record "pass" "system DNS works after removal"
    else
        record "FAIL" "system DNS works after removal"
    fi
fi

# MARK: - Safari rules (ADR 0043)

# The demo policies: revision 3 denies only blocked.wardaxis.test, revision 7 also example.net. So an
# older policy that the extension wrongly accepts makes example.net load.
readonly OLDER_POLICY=(-WardAxisDemoFilterPolicy)
readonly NEWER_POLICY=(-WardAxisDemoFilterPolicy -WardAxisDemoLookupProbe)
# The extension's handler writes one line per check: "Safari rules built" (info for a new policy, debug
# for a known one), "Safari rules withdrawn" (debug) or the reason of a refusal. macOS stores no debug
# line, so the steps read a live stream. A check comes at each alarm, once a minute, and at each push.
readonly ALARM_LIMIT=90
SAFARI_LOG="$CHECK_DIR/safari.log"
readonly SAFARI_LOG
safari_log_pid=""

start_safari_log() {
    [[ -z "$safari_log_pid" ]] || return 0
    log stream --level debug --style compact --predicate \
        "subsystem BEGINSWITH \"$(bundle_id_of "$WARDAXIS_DEST")\" AND category == \"filter\" AND eventMessage CONTAINS \"Safari rules\"" \
        >"$SAFARI_LOG" 2>/dev/null &
    safari_log_pid=$!
    trap 'kill "$safari_log_pid" 2>/dev/null; rm -f "$SAFARI_LOG"' EXIT
    sleep 2
}

# safari_log_mark: where the log ends now, for wait_for_safari_log.
safari_log_mark() { wc -l <"$SAFARI_LOG" | tr -d ' '; }

# wait_for_safari_log MARK TEXT SECONDS: waits for a line with TEXT after MARK.
wait_for_safari_log() {
    local deadline=$((SECONDS + $3))
    while ((SECONDS <= deadline)); do
        grep -qF "$2" <<<"$(tail -n "+$(($1 + 1))" "$SAFARI_LOG")" && return 0
        sleep 1
    done
    return 1
}

# expect_safari_log MARK TEXT SECONDS "title"
expect_safari_log() {
    if wait_for_safari_log "$1" "$2" "$3"; then record "pass" "$4"; else record "FAIL" "$4"; fi
}

quit_safari() {
    local _
    pkill -x Safari 2>/dev/null || true
    for _ in {1..20}; do
        pgrep -x Safari >/dev/null || return 0
        sleep 0.5
    done
    return 1
}

# open_in_safari HOST: the query makes each request a new one, so that no cached page answers.
open_in_safari() {
    show "https://$1/?t=$(date +%s)"
    sleep 5
}

# The app stores its policy when the URL filter is turned on. The switch goes off again at once: the
# filter has no server here, and the rules follow the stored policy, not the switch.
# url_filter_on [first]: `first` when macOS holds no configuration of the filter yet, so it asks.
url_filter_on() {
    act "Turn on Block the domains of the policy on the URL Filter tab" set urlFilter.toggle on
    if [[ "${1:-}" == first ]]; then
        allow_consent
        manual "Choose Allow in the macOS prompt (you type the password if it asks)" allow
    fi
    await_row urlFilter.state "On" "Wait until State reads On"
}
url_filter_off() {
    act "Turn off Block the domains of the policy on the URL Filter tab" set urlFilter.toggle off
    await_row urlFilter.state "Off" "Wait until State reads Off"
}

# open_settings: a press while the splash screen still fades out is lost, although Accessibility
# reports it as delivered, so the sheet's own button decides. On macOS 27.2 a press can stay without
# effect after that too, and a click works.
open_settings() {
    local press _wait
    if $ax_ready; then
        for press in press press click click; do
            "$AX" "$press" home.settings || continue
            for _wait in {1..6}; do
                if "$AX" present consent.withdrawButton.urlFilter; then
                    printf 'auto  Open Settings in WardAxis\n'
                    return 0
                fi
                sleep 0.5
            done
        done
        printf 'The script could not do this itself.\n'
    fi
    manual "Open Settings in WardAxis"
}

withdraw_url_filter() {
    reopen_app home
    open_settings
    act "Under Protections, select Withdraw Consent for the URL filter" press consent.withdrawButton.urlFilter
    sleep 1
    # The dialog's button sits above the row's in the tree, and the first match is the shallowest one.
    act "Confirm with Withdraw Consent" press-title "Withdraw Consent"
}

# expect_safari_section REVISION: the Safari section of the URL Filter tab (ADR 0044). The tab reads the
# extension's report every 30 s.
expect_safari_section() {
    see_that "Does the Safari section of the URL Filter tab read State Serving a policy, Policy revision $1 and Installation Installed (within a minute)?" \
        "tab shows revision $1 as installed in Safari" safari_section_reads "$1"
}
safari_section_reads() {
    "$AX" wait urlFilter.safari.state "Serving a policy" 60 \
        && "$AX" wait urlFilter.safari.revision "$1" 60 \
        && "$AX" wait urlFilter.safari.installation "Installed" 60
}
# extension_off_warning: the tab warns that the extension is off, within 40 s of its opening.
extension_off_warning() {
    local _
    for _ in {1..40}; do
        "$AX" present urlFilter.safari.extensionOff && return 0
        sleep 1
    done
    return 1
}

group="safari"

if step "Turn on the Safari extension" "The script stores a policy that does not deny example.net; you turn the WardAxis extension on in Safari."; then
    start_safari_log
    # The extension keeps the highest revision it accepted, also after a withdrawal. Without this
    # reset an earlier run's revision 7 makes it refuse the revision 3 this step starts from.
    quit_safari || record "FAIL" "Safari quits before the reset"
    safari_id="$(bundle_id_of "$WARDAXIS_DEST/Contents/PlugIns/SafariWebExtension.appex")"
    # In a subshell, because lib.sh's fail would end the whole run.
    if ! valid_bundle_id "$safari_id" || ! (remove_app_data "$safari_id"); then
        manual "In Finder, move ~/Library/Containers/${safari_id:-the WardAxis Safari extension} to the Trash"
    fi
    relaunch_with_demo_policy urlFilter "${OLDER_POLICY[@]}"
    url_filter_on first
    url_filter_off
    open_in_safari example.net
    mark="$(safari_log_mark)"
    manual "In Safari -> Settings -> Extensions turn on WardAxis. The whole settings window must be on screen with nothing over it: use a display of at least 1280 x 960 and hide the Dock" safari-on
    expect_safari_log "$mark" "Safari rules built" "$ALARM_LIMIT" "extension reads the policy"
    expect_safari_section 3
    open_in_safari blocked.wardaxis.test
    confirm "Does Safari say that a content blocker blocked the page?" "denied host is blocked in Safari" see-blocked blocked.wardaxis.test
    open_in_safari example.net
    confirm "Does https://example.net load?" "other host loads in Safari" see-loaded example.net
fi

if step "Safari rule update and older policy" "Leave Safari open. The script stores a newer policy that denies example.net, then the older one again."; then
    start_safari_log
    relaunch_with_demo_policy urlFilter "${NEWER_POLICY[@]}"
    # Right after an alarm the next one is almost a minute away, so a check within seconds of the
    # change is the app's push.
    mark="$(safari_log_mark)"
    if wait_for_safari_log "$mark" "Safari rules" "$ALARM_LIMIT"; then
        alarm_at=$SECONDS
        mark="$(safari_log_mark)"
        url_filter_on
        changed_at=$SECONDS
        if wait_for_safari_log "$mark" "Safari rules built" 15 && ((SECONDS - alarm_at < 50)); then
            record "pass" "push brings the new policy (at most $((SECONDS - changed_at)) s)"
        else
            record "FAIL" "push brings the new policy ($((SECONDS - alarm_at)) s after the last alarm)"
        fi
    else
        record "FAIL" "push brings the new policy (no alarm seen before the change)"
        url_filter_on
        sleep "$ALARM_LIMIT"
    fi
    url_filter_off
    expect_safari_section 7
    open_in_safari example.net
    confirm "Does Safari say that a content blocker blocked the page?" "newly denied host is blocked in Safari" see-blocked example.net

    relaunch_with_demo_policy urlFilter "${OLDER_POLICY[@]}"
    mark="$(safari_log_mark)"
    url_filter_on
    url_filter_off
    expect_safari_log "$mark" "policy revision is older than the accepted one" "$ALARM_LIMIT" "older policy is refused"
    open_in_safari example.net
    confirm "Is the page still blocked by a content blocker?" "older policy lifts no block" see-blocked example.net
fi

if step "Safari rule withdrawal and idle checks" "Leave Safari open. The script withdraws the URL filter consent, then waits 5 minutes. Do not touch Safari meanwhile."; then
    start_safari_log
    mark="$(safari_log_mark)"
    withdraw_url_filter
    expect_safari_log "$mark" "Safari rules withdrawn" "$ALARM_LIMIT" "withdrawal reaches the extension"
    open_in_safari example.net
    confirm "Does https://example.net load?" "withdrawal clears the rules" see-loaded example.net
    mark="$(safari_log_mark)"
    sleep 300
    checks=$(($(safari_log_mark) - mark))
    # Five alarms, one more or less at the edges. Many more would be a loop.
    if ((checks >= 4 && checks <= 7)); then
        record "pass" "idle Safari still checks once a minute ($checks in 5 minutes)"
    else
        record "FAIL" "idle Safari still checks once a minute ($checks in 5 minutes)"
    fi
fi

if step "Policy change while Safari is closed" "The script quits Safari, stores the newer policy and opens Safari again. At the end it withdraws the consent."; then
    start_safari_log
    quit_safari || record "FAIL" "Safari quits before the change"
    relaunch_with_demo_policy urlFilter "${NEWER_POLICY[@]}"
    url_filter_on first
    url_filter_off
    sleep 5
    if pgrep -x Safari >/dev/null; then record "FAIL" "change does not launch Safari"; else record "pass" "change does not launch Safari"; fi
    mark="$(safari_log_mark)"
    show "https://example.com"
    expect_safari_log "$mark" "Safari rules built" "$ALARM_LIMIT" "Safari takes the policy when it starts"
    open_in_safari example.net
    confirm "Does Safari say that a content blocker blocked the page?" "denied host is blocked after Safari starts" see-blocked example.net
    mark="$(safari_log_mark)"
    withdraw_url_filter
    expect_safari_log "$mark" "Safari rules withdrawn" "$ALARM_LIMIT" "last withdrawal clears the rules"
    manual "Turn WardAxis off again in Safari -> Settings -> Extensions" safari-off
    reopen_app urlFilter
    see_that "Does the Safari section of the URL Filter tab warn that the extension is off?" "tab warns that the Safari extension is off" extension_off_warning
fi

group="always"

if step "Logs" "Nothing to do; the script reads the filter and DNS log of this run."; then
    minutes=$(( ($(date +%s) - $(date -j -f '%Y-%m-%d %H:%M:%S' "$STARTED" +%s)) / 60 + 1 ))
    if "$DIR/check-logs.sh" "$minutes"; then record "pass" "logs hold fixed error names"; else record "FAIL" "logs hold fixed error names"; fi
fi

printf '\n\033[1mSummary\033[0m (started %s)\n' "$STARTED"
printf '%s\n' "${results[@]:-nothing run}"
(umask 077 && printf '%s\n' "${results[@]:-nothing run}" >"$CHECK_DIR/results.txt")
printf '\nWhen you are done: vm/collect-report.sh for an issue, then vm/cleanup.sh.\n'
! grep -q '^FAIL' <<<"$(printf '%s\n' "${results[@]:-}")"
