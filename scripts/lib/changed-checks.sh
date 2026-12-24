#!/bin/bash
# Names the VM and device check groups that the uncommitted files touch, for "test on vm" and
# "test on iphone" without "all" (docs/TEST-DEVICES.md, ADR 0039 D6). Runs on the development Mac.
# Bash 3.2 compatible.
#
# Usage: changed-checks.sh vm|ios|tvos
#        changed-checks.sh --self-test
#
# Output, tab separated:
#   run   GROUP PATH   GROUP must run because of PATH; one line per group and path
#   none  PATH         a product file that no group of this platform checks
# Documents, unit tests and the check scripts themselves print nothing.
#
# Exit: 0 (also with no output), 1 the self-test failed, 2 bad input or no git tree.
#
# A path the table does not know selects every group, so a new area is never skipped
# without a word: add its row to `groups_for` with the change that creates it.
#
# Trust boundary: file names come from the working tree. They are matched against fixed
# patterns and printed with control characters replaced, and never run or opened.

set -euo pipefail

ROOT="$(cd -- "$(dirname -- "$0")/../.." && pwd -P)"
readonly ROOT
# shellcheck source-path=SCRIPTDIR source=host.sh
source "$ROOT/scripts/lib/host.sh"

# groups_for PATH: sets VM and DEVICE to the groups that check PATH, and KIND to product or
# support. The first match wins, so a specific row comes before a general one.
groups_for() {
    VM="" DEVICE="" KIND=product
    case "$1" in
        # Never part of a check: documents, unit tests and what does not ship in the app.
        *.md | docs/* | roadmap/* | AppStore/* | Server/* | Agents/* | .github/* | ci_scripts/* | scripts/* \
            | .gitignore | .swiftformat | LICENSE | logo.png | Configurations/local.xcconfig.example \
            | Configurations/tests/* | Configurations/export/* | WardAxis.xcodeproj/*.xctestplan)
            KIND=support ;;
        Packages/*/Tests/* | Packages/*TestSupport/* | Packages/*/scripts/* | Packages/WardAxisManagementAPI/* \
            | Tests/UnitTests/* | Tests/SafariExtension/* | Source/Shared/Mocks/Mock*)
            KIND=support ;;
        Tests/UITests/AppTourUITests.swift) DEVICE="tour" ;;
        Tests/UITests/URLFilterDeviceUITests.swift) DEVICE="url-filter" ;;
        Tests/UITests/DNSTunnelDeviceUITests.swift) DEVICE="dns-tunnel" ;;
        Tests/UITests/SafariRulesDeviceUITests.swift) DEVICE="safari" ;;
        Tests/UITests/DeviceCheckSupport.swift | Tests/UITests/LaunchUITests.swift) KIND=support ;;

        Extensions/NetworkFilter/* | Packages/WardAxisFilter/* | Source/Shared/Services/FilterConfiguration/* \
            | Source/Shared/Services/ProviderDiagnostics/* | Source/Shared/Features/NetworkFilter/*)
            VM="network-filter" ;;
        Extensions/DNSProxy/* | Source/Shared/Services/DNSProxy*/* | Source/Shared/Features/DNSProxy/*)
            VM="dns" ;;
        Extensions/PacketTunnel/* | Source/Shared/Services/PacketTunnelConfiguration/* \
            | Source/Shared/Features/PacketTunnel/*)
            DEVICE="dns-tunnel" ;;
        Packages/WardAxisDNS/*)
            VM="dns" DEVICE="dns-tunnel" ;;
        Source/Shared/Services/SystemExtension/* | Source/Shared/Features/SystemExtension/* \
            | Source/Shared/Services/ProviderChannel/*)
            VM="network-filter dns" ;;
        Extensions/URLFilter/* | Source/Shared/Services/URLFilterConfiguration/* \
            | Source/Shared/Features/URLFilter/* | Packages/WardAxisPolicy/Sources/WardAxisPolicy/URLFilter*)
            VM="safari" DEVICE="url-filter safari" ;;
        Extensions/SafariWebExtension/* | Source/Shared/Services/SafariRules/* \
            | Packages/WardAxisPolicy/Sources/WardAxisPolicy/SafariBlockingRules.swift \
            | Packages/WardAxisPolicy/Sources/WardAxisPolicy/SafariRulesStatus.swift \
            | Packages/WardAxisPolicy/Sources/WardAxisPolicy/PrivateFileWriter.swift \
            | Source/Shared/Services/Consent/*)
            VM="safari" DEVICE="safari" ;;
        Source/Shared/Features/Consent/*)
            VM="network-filter safari" DEVICE="dns-tunnel safari" ;;

        Packages/WardAxisPolicy/* | Packages/WardAxisCore/* | Source/Shared/Mocks/DemoFilterPolicy.swift \
            | Source/Shared/Services/ConfigurationCallSupport.swift | Configurations/*)
            VM="$VM_ALL" DEVICE="$DEVICE_ALL" ;;

        # App wiring and the other screens; the VM has no group that only opens the app.
        Source/Shared/Core/* | Source/Shared/Application.swift | Source/Shared/Navigation/* \
            | Source/Shared/Views/* | Source/Shared/Design/* | Source/Shared/Controls/* \
            | Source/Shared/Accessibility/* | Source/Shared/Localization/* | Source/Shared/Logger/* \
            | Source/Shared/Extensions/* | Source/Shared/ViewModifiers/* | Source/Shared/Helpers/* \
            | Source/Shared/Closure/* | Source/Shared/Services/Alert/* | Source/Shared/Services/DecisionEvents/* \
            | Source/Shared/Features/Decisions/* | Source/Shared/Features/Help/* | Source/Shared/Features/Home/* \
            | Source/Shared/Features/Logs/* | Source/Shared/Features/Settings/* | Source/Shared/Features/Splash/* \
            | Source/Shared/Mocks/DemoDecisionEventSource.swift | Source/iOS/* | Source/macOS/* | Resources/* \
            | WardAxis.xcodeproj/* | Packages/WardAxisTelemetry/* | Packages/WardAxisManagement/* \
            | Extensions/MailExtension/* | Extensions/TransparentProxy/* | Services/Agent/*)
            DEVICE="tour" ;;

        *) VM="$VM_ALL" DEVICE="$DEVICE_ALL" ;;
    esac
}

# select_groups PLATFORM: reads NUL-separated paths and prints the lines described above.
select_groups() {
    local platform="$1" path shown group groups
    while IFS= read -r -d '' path; do
        groups_for "$path"
        [[ "$KIND" == product ]] || continue
        shown="$(printf '%s' "$path" | LC_ALL=C tr '\001-\037\177' '?')"
        groups="$DEVICE"
        [[ "$platform" != vm ]] || groups="$VM"
        local printed=false
        for group in $groups; do
            if [[ "$platform" == tvos ]]; then
                case " $TVOS_ALL " in *" $group "*) ;; *) continue ;; esac
            fi
            printf 'run\t%s\t%s\n' "$group" "$shown"
            printed=true
        done
        $printed || printf 'none\t%s\n' "$shown"
    done
}

# changed_paths TREE: every uncommitted path, new and deleted ones included. Without rename
# detection a moved file counts under both names.
changed_paths() {
    git -C "$1" diff --no-renames --name-only -z HEAD --
    git -C "$1" ls-files -z --others --exclude-standard
}

self_test() {
    local failures=0 work
    # expect PLATFORM PATH GROUPS: GROUPS is the space-separated result, none, or - for no output.
    expect() {
        local got
        got="$(printf '%s\0' "$2" | select_groups "$1" | awk -F'\t' '{ print ($1 == "run") ? $2 : "none" }' | tr '\n' ' ')"
        got="${got% }"
        if [[ "${got:--}" != "$3" ]]; then
            printf 'FAIL  %s %s: got %s, expected %s\n' "$1" "$2" "${got:--}" "$3"
            failures=$((failures + 1))
        fi
    }
    expect vm Extensions/NetworkFilter/main.swift "network-filter"
    expect ios Extensions/NetworkFilter/main.swift "none"
    expect vm Source/Shared/Services/DNSProxyPolicy/DNSProxyPolicyClient.swift "dns"
    expect tvos Extensions/PacketTunnel/PacketTunnelProvider.swift "dns-tunnel"
    expect vm Packages/WardAxisDNS/Sources/WardAxisDNS/DNSMessage.swift "dns"
    expect ios Packages/WardAxisDNS/Sources/WardAxisDNS/DNSMessage.swift "dns-tunnel"
    expect vm Source/Shared/Services/ProviderChannel/ExchangeGate.swift "network-filter dns"
    expect ios Packages/WardAxisPolicy/Sources/WardAxisPolicy/URLFilterKeywords.swift "url-filter safari"
    expect tvos Extensions/URLFilter/URLFilterControlProvider.swift "none"
    expect vm Extensions/SafariWebExtension/Resources/background.js "safari"
    expect ios Packages/WardAxisPolicy/Sources/WardAxisPolicy/SafariRulesStatus.swift "safari"
    expect ios Source/Shared/Services/Consent/ConsentStore.swift "safari"
    expect vm Source/Shared/Features/Consent/ConsentView.swift "network-filter safari"
    expect vm Packages/WardAxisPolicy/Sources/WardAxisPolicy/HostMatching.swift "$VM_ALL"
    expect ios Configurations/Entitlements/App-iOS.entitlements "$DEVICE_ALL"
    expect tvos Configurations/base.xcconfig "$TVOS_ALL"
    expect ios Source/Shared/Core/Container/AppContainer.swift "tour"
    expect vm Source/Shared/Core/Container/AppContainer.swift "none"
    expect ios Tests/UITests/SafariRulesDeviceUITests.swift "safari"
    expect ios docs/ARCHITECTURE.md "-"
    expect vm Packages/WardAxisPolicy/Tests/WardAxisPolicyTests/New.swift "-"
    expect vm Source/Shared/Mocks/MockTunnelManager.swift "-"
    expect vm "Extensions/New Area/File.swift" "$VM_ALL"
    expect ios Source/Shared/Services/NewService/NewService.swift "$DEVICE_ALL"

    work="$(mktemp -d)"
    (
        cd "$work"
        git init -q .
        mkdir -p Extensions/DNSProxy Extensions/NetworkFilter "Source/Shared/Logger" docs
        echo one >Extensions/DNSProxy/moved.swift
        echo two >Extensions/NetworkFilter/deleted.swift
        echo three >docs/kept.md
        git add .
        git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm t
    )
    [[ -z "$(changed_paths "$work" | select_groups vm)" ]] || {
        echo "FAIL  a clean tree selects a group"
        failures=$((failures + 1))
    }
    (
        cd "$work"
        git mv Extensions/DNSProxy/moved.swift docs/moved.swift
        rm Extensions/NetworkFilter/deleted.swift
        echo new >"Source/Shared/Logger/a new file.swift"
    )
    local got
    got="$(changed_paths "$work" | select_groups vm | cut -f1,2 | sort | tr '\t\n' '  ')"
    [[ "$got" == "none Source/Shared/Logger/a new file.swift run dns run network-filter " ]] || {
        printf 'FAIL  moved, deleted and new files: got %s\n' "$got"
        failures=$((failures + 1))
    }
    rm -rf -- "$work"
    ((failures == 0)) || return 1
    echo "self-test passed"
}

case "${1:-}" in
    vm | ios | tvos)
        (($# == 1)) || die "one platform only"
        git -C "$ROOT" rev-parse --verify -q HEAD >/dev/null || die "no git tree at the repository root"
        changed_paths "$ROOT" | select_groups "$1"
        ;;
    --self-test) self_test ;;
    *)
        sed -n '6,8p' "$0" >&2
        exit 2
        ;;
esac
