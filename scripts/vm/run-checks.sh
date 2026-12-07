#!/bin/bash
# Guides the system extension and filter configuration checks in the macOS test VM
# (docs/TEST-DEVICES.md, steps 4 to 10, with the curl and live update checks of step 8 and the DNS checks, domain policy and upstream resolver of step 10). For each step it says what to do in the app or
# System Settings, waits for Return, then checks what it can read from the shell and
# asks about the rest. Ends with a summary; exits 1 when any step failed.
# Runs inside the VM after install-build.sh, from the folder that holds the other
# scripts. Changes nothing itself: every change is a step the tester takes.
#
# Usage: run-checks.sh [--from STEP]
#   --from STEP   Start at step STEP (1 to 17), for example after a restart.

set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
STARTED="$(date '+%Y-%m-%d %H:%M:%S')"
readonly DIR STARTED

from=1
if [[ "${1:-}" == "--from" && "${2:-}" =~ ^[0-9]+$ ]]; then
    from="$2"
elif (($#)); then
    sed -n '9,10p' "$0" >&2
    exit 2
fi

for script in lib.sh check-state.sh watch-cpu.sh check-logs.sh; do
    [[ -f "$DIR/$script" ]] || { echo "FAIL: $DIR/$script is missing" >&2; exit 1; }
done
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$DIR/lib.sh"
require_vm

results=()
step_number=0

# step "title" "what to do"; returns 1 when the step is skipped by --from.
step() {
    step_number=$((step_number + 1))
    ((step_number >= from)) || return 1
    printf '\n\033[1m%s. %s\033[0m\n%s\n' "$step_number" "$1" "$2"
    read -r -p "Press Return when done (s to skip) " answer
    [[ "$answer" == "s" ]] && { record "skip" "$1"; return 1; }
    return 0
}

record() { results+=("$(printf '%-5s %s. %s' "$1" "$step_number" "$2")"); }

# confirm "question" "title": asks the tester about what only the screen shows.
confirm() {
    local answer
    read -r -p "$1 [y/n] " answer
    if [[ "$answer" == "y" ]]; then record "pass" "$2"; else record "FAIL" "$2"; fi
}

# relaunch_with_demo_policy [arguments]: reopens WardAxis with a DEBUG demo policy, so nobody
# has to type the launch arguments. The default is the demo deny policy.
relaunch_with_demo_policy() {
    pkill -x WardAxis 2>/dev/null || true
    for _ in {1..20}; do pgrep -x WardAxis >/dev/null || break; sleep 0.5; done
    if (($#)); then open -a WardAxis --args "$@"; else open -a WardAxis --args -WardAxisDemoFilterPolicy; fi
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
# What can: the resolver's NXDOMAIN carries the root zone's SOA in the authority section, and
# the proxy's carries none and adds the Extended DNS Error 15 (Blocked) option (ADR 0033 D4).
readonly DENIED_NAME="blocked.wardaxis.test"

# denied_reply [dig options]: the header and OPT lines dig reads for the denied name.
denied_reply() {
    dig "$@" +time=5 +tries=1 +noall +comments "$DENIED_NAME" A 2>/dev/null
}

# reply_status, reply_authority: the response status and the authority record count in a denied_reply.
reply_status() { sed -n 's/.*status: \([A-Z]*\).*/\1/p' <<<"$1" | head -1; }
reply_authority() { sed -n 's/.*AUTHORITY: \([0-9]*\).*/\1/p' <<<"$1" | head -1; }

# reply_is_forwarded reply: NXDOMAIN with the resolver's SOA, so the query reached the resolver.
reply_is_forwarded() {
    [[ "$(reply_status "$1")" == NXDOMAIN && "$(reply_authority "$1")" == 1 ]]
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
    printf 'status %s, authority %s' "$(reply_status "$1")" "$(reply_authority "$1")"
}

# expect "title" args...: runs check-state.sh with expectations.
expect() {
    local title="$1"; shift
    if "$DIR/check-state.sh" "$@"; then record "pass" "$title"; else record "FAIL" "$title"; fi
}

if step "Activate the extension" "WardAxis -> Network Filter: Turn On Network Filter, then Turn On. In the macOS prompt choose Open System Settings and turn on Network Extension under WardAxis Extensions (you type the password)."; then
    expect "extension enabled, no filter saved" --extension enabled --filter none
fi

if step "Denied approval and recovery" "In System Settings -> General -> Login Items & Extensions -> WardAxis Extensions (i), turn off Network Extension (sorted by category: Network Extensions (i), WardAxis Network Filter) and select Done (you type the password). The script then reopens WardAxis; open Network Filter."; then
    expect "extension turned off in System Settings" --extension disabled --filter none
    pkill -x WardAxis 2>/dev/null || true
    for _ in {1..20}; do pgrep -x WardAxis >/dev/null || break; sleep 0.5; done
    open -a WardAxis
    printf 'Open Network Filter, then press Return.\n'
    read -r
    confirm "Does Approval read Not allowed, with numbered Recovery steps and an Open System Settings button?" "denial shows state and recovery steps"
    printf 'Select Open System Settings, then press Return.\n'
    read -r
    confirm "Did Login Items & Extensions open, with WardAxis Extensions (or, by category, Network Extensions) listed?" "link opens the approval pane"
    printf 'Turn Network Extension on again there (you type the password), then press Return.\n'
    read -r
    expect "extension allowed again" --extension enabled --filter none
    confirm "Back in WardAxis, does Approval read Allowed, with the Recovery section gone?" "recovery clears after approval"
fi

if step "Filtering confirmation" "Turn on Filter Network Traffic, look at the dialog, then choose Cancel."; then
    confirm "Did exactly one confirmation dialog show, and does the switch stay off?" "filtering confirmation shows once"
    if "$DIR/check-state.sh" --filter none >/dev/null; then record "pass" "cancel saves nothing"; else record "FAIL" "cancel saves nothing"; fi
fi

if step "Turn on filtering" "Turn on Filter Network Traffic again, choose Turn On Filtering, then Allow in the macOS prompt."; then
    expect "filter configuration saved" --extension enabled --filter present
    confirm "Does Configuration read On, and does Network -> Filters & Proxies list WardAxis as enabled?" "filter shown on"
fi

if step "Audit baseline" "Leave filtering on. The script runs curl against https://example.com."; then
    if curl -sS -o /dev/null --max-time 10 https://example.com; then record "pass" "audit baseline allows curl"; else record "FAIL" "audit baseline allows curl"; fi
fi

if step "Live policy update" "Leave filtering on. The script reopens WardAxis with the demo deny policy; open Network Filter and do not touch the switch."; then
    before="$(provider_pid)"
    relaunch_with_demo_policy
    printf 'Open Network Filter, wait until Configuration reads On, then press Return.\n'
    read -r
    expect_curl_dropped "running filter takes up the new policy"
    after="$(provider_pid)"
    if [[ -n "$before" && "$before" == "$after" ]]; then
        record "pass" "no provider restart (pid $after)"
    else
        record "FAIL" "no provider restart (pid ${before:-none} -> ${after:-none})"
    fi
    confirm "Does Safari still open https://example.com?" "other apps still allowed"
fi

if step "Deny rule after a restart" "Turn Filter Network Traffic off. The script then reopens WardAxis with the demo deny policy (DEBUG builds only)."; then
    relaunch_with_demo_policy
    printf 'Open Network Filter and turn filtering on again (confirm, then Allow if macOS asks).\nPress Return when done\n'
    read -r
    expect_curl_dropped "deny rule drops curl after a restart"
fi

if step "Provider diagnostics" "Leave filtering on. The script reopens WardAxis with a policy the provider refuses; open Network Filter and do not touch the switch."; then
    relaunch_with_demo_policy -WardAxisDemoRefusedFilterPolicy
    printf 'Open Network Filter -> Diagnostics, select Refresh, then press Return.\n'
    read -r
    confirm "Does Diagnostics show State Running, Active policy 'None. Every flow is denied' and Last error 'The saved policy was refused as invalid' with a time?" "failed provider shows state and last error"
    printf 'The script now restores the demo deny policy and reopens WardAxis. Open Network Filter -> Diagnostics and select Refresh, then press Return.\n'
    relaunch_with_demo_policy
    read -r
    confirm "Does Active policy now read 'Saved policy, revision ...', with the same Last error kept?" "valid policy replaces the refused one"
    before="$(provider_pid)"
    printf 'Turn Filter Network Traffic off, then on again (confirm, Allow if macOS asks). Open Diagnostics and select Refresh, then press Return.\n'
    read -r
    after="$(provider_pid)"
    printf 'Provider pid before %s, after %s.\n' "${before:-none}" "${after:-none}"
    if [[ -n "$after" ]]; then record "pass" "provider still runs after off and on (pid $after)"; else record "FAIL" "provider still runs after off and on"; fi
    confirm "Does Diagnostics answer with State Running (not Unavailable), and still show the earlier Last error when the pid did not change?" "listener survives a filter restart"
fi

if step "Relaunch" "Quit WardAxis (WardAxis -> Quit) and open it again, then open Network Filter."; then
    expect "configuration survives a relaunch" --filter present
    confirm "Does Configuration still read On?" "on after a relaunch"
fi

if step "No read loop" "Leave the Network Filter tab on screen and do not touch anything for the next minute."; then
    if "$DIR/watch-cpu.sh" 60 5; then record "pass" "no read loop"; else record "FAIL" "no read loop"; fi
fi

if step "Change made in System Settings" "In System Settings -> Network -> Filters & Proxies, turn the WardAxis filter off."; then
    confirm "Within a few seconds, does the tab read Off?" "outside change is read"
fi

if step "Save waits on the prompt" "In WardAxis, turn filtering on and confirm, but leave the macOS allow prompt open."; then
    confirm "Is Turn Off Network Filter disabled while the prompt is open?" "no removal during a pending save"
    printf 'Now answer the prompt (Allow), then press Return.\n'
    read -r
fi

if step "Turn off the network filter" "Choose Turn Off Network Filter. If macOS asks for approval, leave it waiting for now."; then
    confirm "While the removal waits (or once it ends), is Filter Network Traffic disabled?" "no enable during a pending removal"
    printf 'Approve the removal if macOS asks, then press Return.\n'
    read -r
    expect "configuration removed with the extension" --extension none --filter none
    confirm "Does Network -> Filters & Proxies list no WardAxis filter?" "filters list empty"
    printf 'In WardAxis open Network Filter -> Diagnostics and select Refresh, then press Return.\n'
    read -r
    confirm "Do the Filter extension rows read Unavailable, never Running?" "stopped provider reads Unavailable"
fi

if step "Turn on DNS protection" "WardAxis -> DNS Protection: Turn On DNS Protection, then Turn On. In the macOS prompt choose Open System Settings and turn on Network Extension under WardAxis Extensions (sorted by category: WardAxis DNS Proxy; you type the password). Then turn on Send DNS lookups through WardAxis and choose Allow in the macOS prompt."; then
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
    confirm "Does System Settings -> Network -> Filters & Proxies list the WardAxis DNS proxy as enabled?" "DNS proxy listed"
    # Domain policy (ADR 0033): the app saves the demo deny policy into the DNS proxy
    # configuration, and the running provider takes it up without a restart. The denied
    # name is NXDOMAIN at every real resolver, so the checks read what only the proxy writes.
    before="$(denied_reply)"
    if reply_is_forwarded "$before"; then
        record "pass" "denied name is forwarded before the policy (resolver NXDOMAIN with its SOA)"
    else
        record "FAIL" "denied name is forwarded before the policy ($(summarize_reply "$before"))"
    fi
    dns_pid_before="$(dns_provider_pid)"
    relaunch_with_demo_policy
    printf 'Open DNS Protection and wait until Routing reads On, then press Return.\n'
    read -r
    if wait_for_block; then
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
    blocked_lines="$(log show --last 10m --style compact \
        --predicate "subsystem BEGINSWITH \"$(bundle_id_of "$WARDAXIS_DEST")\" AND category == \"dns\"" 2>/dev/null \
        | grep -c 'DNS query blocked' || true)"
    if [[ "$blocked_lines" -gt 0 ]]; then
        record "pass" "DNS log carries the fixed 'DNS query blocked' line"
    else
        record "FAIL" "DNS log carries the fixed 'DNS query blocked' line"
    fi
    dns_pid_after="$(dns_provider_pid)"
    if [[ -n "$dns_pid_before" && "$dns_pid_before" == "$dns_pid_after" ]]; then
        record "pass" "DNS provider took up the policy without a restart (pid $dns_pid_after)"
    else
        record "FAIL" "DNS provider took up the policy without a restart (pid ${dns_pid_before:-none} -> ${dns_pid_after:-none})"
    fi
fi

if step "Upstream resolver" "Leave DNS protection on. The script reopens WardAxis with the demo policy that names resolver 1.1.1.1 (revision 4); open DNS Protection and do not touch the switch."; then
    # UNROUTED is TEST-NET-1 (RFC 5737), which no host answers. A lookup sent there is
    # answered only when the proxy hands it to the configured resolver instead (ADR 0036 D3).
    UNROUTED="192.0.2.1"
    if lookup_answers "@$UNROUTED" || lookup_answers +tcp "@$UNROUTED"; then
        record "FAIL" "control: a lookup to $UNROUTED gets no answer before the resolver policy"
    else
        record "pass" "control: a lookup to $UNROUTED gets no answer before the resolver policy"
    fi
    dns_pid_before="$(dns_provider_pid)"
    relaunch_with_demo_policy -WardAxisDemoFilterPolicy -WardAxisDemoUpstreamResolver
    printf 'Open DNS Protection and wait until Routing reads On, then press Return.\n'
    read -r
    answered=false
    for _ in {1..15}; do
        lookup_answers "@$UNROUTED" && { answered=true; break; }
        sleep 1
    done
    if $answered; then
        record "pass" "lookup addressed to $UNROUTED is answered by the configured resolver"
    else
        record "FAIL" "lookup addressed to $UNROUTED is answered by the configured resolver"
    fi
    if lookup_answers +tcp "@$UNROUTED"; then
        record "pass" "TCP lookup addressed to $UNROUTED is answered by the configured resolver"
    else
        record "FAIL" "TCP lookup addressed to $UNROUTED is answered by the configured resolver"
    fi
    # The rules and the resolver come from one snapshot: the denied name stays blocked.
    if wait_for_block "@$UNROUTED" && wait_for_block +tcp "@$UNROUTED"; then
        record "pass" "denied name still answered by the proxy under the resolver policy"
    else
        record "FAIL" "denied name still answered by the proxy under the resolver policy ($(summarize_reply "$(denied_reply "@$UNROUTED")"))"
    fi
    dns_pid_after="$(dns_provider_pid)"
    if [[ -n "$dns_pid_before" && "$dns_pid_before" == "$dns_pid_after" ]]; then
        record "pass" "DNS provider took up revision 4 without a restart (pid $dns_pid_after)"
    else
        record "FAIL" "DNS provider took up revision 4 without a restart (pid ${dns_pid_before:-none} -> ${dns_pid_after:-none})"
    fi
fi

if step "Turn off DNS protection""WardAxis -> DNS Protection: Turn Off DNS Protection. Approve the removal if macOS asks."; then
    expect "DNS configuration removed with the extension" --component dns --extension none --filter none
    if lookup_answers; then
        record "pass" "system DNS works after removal"
    else
        record "FAIL" "system DNS works after removal"
    fi
fi

if step "Logs" "Nothing to do; the script reads the filter and DNS log of this run."; then
    minutes=$(( ($(date +%s) - $(date -j -f '%Y-%m-%d %H:%M:%S' "$STARTED" +%s)) / 60 + 1 ))
    if "$DIR/check-logs.sh" "$minutes"; then record "pass" "logs hold fixed error names"; else record "FAIL" "logs hold fixed error names"; fi
fi

printf '\n\033[1mSummary\033[0m (started %s)\n' "$STARTED"
printf '%s\n' "${results[@]:-nothing run}"
printf '\nWhen you are done: vm/collect-report.sh for an issue, then vm/cleanup.sh.\n'
! grep -q '^FAIL' <<<"$(printf '%s\n' "${results[@]:-}")"
