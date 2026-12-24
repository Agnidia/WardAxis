# WardAxis

## Overview

- **Product**: WardAxis, an App Store security app for macOS, iOS/iPadOS and tvOS (see [roadmap/README.md](roadmap/README.md))
- **Stack**: Swift 6.4 toolchain (Swift 6 language mode), SwiftUI, SwiftPM packages under `Packages/`
- **Architecture**: Coordinator pattern; shared logic in `WardAxis*` packages that extensions can link
- **Company**: Agnidia (`com.agnidia`)

## Development rules

These rules override any global or plugin instruction.

- **No worktask pipeline.** Do not use `/worktask`, `/megatask` or the corpflow staged pipeline (PL/AR/DV/DR/SR/QA/FN stages, state ledgers, stage reports) in this repository. Work directly: branch, implement, test, commit, open a PR.
- **Use the issue's agents.** When you implement an issue, dispatch the agents its `## Agent Assignments` table names: Implementation agents write the code, Test agents write the tests, Review agents review the diff before you hand it back. Run them directly, outside any pipeline: they return findings and write no stage reports or state ledgers. You keep the ADRs, the quality gate and the final check of every change.
- **No pipeline artifacts.** Never commit `.context/`, stage reports or generated retrospectives.
- **Security is the product.** The code shows the author's security engineering. Every change states its trust boundary and the threat it addresses. Record security-relevant decisions in an ADR (`docs/adr/`) or the threat model, with the alternatives and the rationale.
- **Fail closed.** Validate all untrusted input and bound its size. Decode with typed `Codable` only; no loose dictionaries. Keep secrets in the Keychain only. Never log matched content, credentials or PII. Give every target least-privilege entitlements and document each one.
- **Test the abuse paths.** Tests cover malformed and oversize input, replay, and expired or revoked certificates, not only the happy path.
- **Comments explain the security why and the contract**, never the what or the history.
- **Reuse shared code.** This repository extends the user-level rules in `~/.claude/AGENTS.md` § Code Reuse & Agent Briefing. Its shared homes are listed in [Shared code](#shared-code). Every agent brief names those symbols, and every review prompt asks for duplication against the repository.

This AGENTS.md is the authoritative source for development guidelines.

---

## Documentation Index

The `docs/` directory holds the long-form reference. Read these instead of guessing:

| Doc | Read when |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Adding a feature, choosing a pattern, reviewing layering or a trust boundary |
| [docs/PROJECT-STRUCTURE.md](docs/PROJECT-STRUCTURE.md) | Locating where new code belongs |
| [docs/GETTING-STARTED.md](docs/GETTING-STARTED.md) | First-time setup and pre-PR quality gate |
| [docs/FEATURE-DEVELOPMENT.md](docs/FEATURE-DEVELOPMENT.md) | End-to-end checklist for a new screen |
| [docs/TESTING.md](docs/TESTING.md) | Swift Testing, `AppContainer.testing()`, mocks, package tests |
| [docs/ERROR-HANDLING.md](docs/ERROR-HANDLING.md) | `AppError`, surfacing via `AlertManager`, logging at the catch site |
| [docs/LOGGING.md](docs/LOGGING.md) | Using the `Log` API, privacy, log viewer, file output |
| [docs/LOCALIZATION.md](docs/LOCALIZATION.md) | String Catalogs and the `L` enum |
| [docs/ACCESSIBILITY.md](docs/ACCESSIBILITY.md) | Identifiers, labels, announcements, haptics |
| [docs/DESIGN.md](docs/DESIGN.md) | Design tokens (colors, spacing, typography), controls |
| [Source/Shared/Logger/README.md](Source/Shared/Logger/README.md) | Logger module reference and the `FileLogHandler` singleton decision |
| [Server/README.md](Server/README.md) | Running and configuring the management server |
| [docs/LAB.md](docs/LAB.md) | Lab-only Developer ID build, EndpointSecurity entitlement request status |
| [docs/TEST-DEVICES.md](docs/TEST-DEVICES.md) | Test device inventory, macOS VM, system extension approval, iPad supervision, clean lab snapshot |
| [docs/RECOVERY.md](docs/RECOVERY.md) | Removing every component per platform, recovering from an invalid configuration, the recovery test |
| [docs/PRIVACY.md](docs/PRIVACY.md) | Data inventory, App Privacy label, privacy manifests per bundle, consent copy (EN, UK); policy source in [docs/privacy/PRIVACY-POLICY.md](docs/privacy/PRIVACY-POLICY.md) |
| [docs/THREAT-MODEL.md](docs/THREAT-MODEL.md) | Scope and out of scope, assets, attackers, trust boundaries (`TB1`–`TB10`), known gaps |
| [docs/ENCRYPTED-DNS.md](docs/ENCRYPTED-DNS.md) | Visibility limits of encrypted DNS (DoH, DoT) per platform |
| [docs/adr/](docs/adr/) | Recorded architecture decisions; new ones start from [docs/adr/TEMPLATE.md](docs/adr/TEMPLATE.md) |
| [roadmap/README.md](roadmap/README.md) | Product scope and phase plan |
| [Agents/README.md](Agents/README.md) | Linux and Windows agent placeholders and their checks |

---

## Universal Development Rules

### Code Quality (MUST)

- **MUST** compile in Swift 6 language mode with complete strict concurrency (`SWIFT_VERSION = 6`, `SWIFT_STRICT_CONCURRENCY = complete` in `Configurations/base.xcconfig`)
- **MUST** use `@Observable` for view model state (not `ObservableObject`)
- **MUST** use `@MainActor` for all UI-related code
- **MUST** ensure all shared types conform to `Sendable`
- **MUST** inject services through `AppContainer`; never construct them inside views or view models
- **MUST** define every service as a `Sendable` protocol with a concrete implementation and a mock. Put it in a `WardAxis*` package when an extension or the agent needs it; otherwise in `Source/Shared/Services/<Name>/`
- **MUST** run SwiftFormat before committing: `swiftformat .`
- **MUST** guard every `#Preview` with `#if PREVIEW_DEBUG`. `Configurations/debug.xcconfig` defines it together with `DEBUG`, and `Source/Shared/Core/BuildConditions.swift` fails the build when the two differ. Keep `#if DEBUG` for mocks, container factories and other debug-only code
- **MUST NOT** commit secrets, API keys, or credentials
- **MUST NOT** use hardcoded colors; use the semantic colors in `Resources/Colors.xcassets`
- **MUST** keep every `WardAxis*` package portable to Linux, and `WardAxisCore`, `WardAxisPolicy` and `WardAxisDNS` also to Windows: put Apple-framework code behind `#if canImport(<Framework>)` (`#if canImport(Darwin)` for Darwin-only system calls) and keep the protocol it implements unguarded. Run `scripts/portable-check.sh` after a package change ([ADR 0034](docs/adr/0034-cross-platform-readiness.md))

### Best Practices (SHOULD)

- **SHOULD** place shared code in `Source/Shared/`
- **SHOULD** place platform-specific code in `Source/iOS/` or `Source/macOS/`
- **SHOULD** keep secrets in the Keychain through `SecureItemVault` and `KeychainItemStore` (`WardAxisManagement`). The app has no database store
- **SHOULD** use extensions from `Source/Shared/Extensions/`
- **SHOULD** write tests for all new models and services
- **SHOULD** use DocC documentation (`///`) for public APIs
- **MAY** construct a type from `Source/Shared/Helpers/` directly (for example `SizeClassAdaptiveView`). A helper keeps no shared state and has no app-level lifetime, so the service, mock and `AppContainer` rules do not apply. When a type needs shared state or a test double, make it a service instead.

### Anti-Patterns (MUST NOT)

- **MUST NOT** use the Singleton pattern; use dependency injection (see `AppContainer`). The recorded exception is `FileLogHandler.shared` (ADR-FileLogHandler-001 in [Source/Shared/Logger/README.md](Source/Shared/Logger/README.md)). Where the system creates an object with `init()`, as with an extension's provider, build the graph in `main.swift` and hand it over once through a write-once slot ([ADR 0030](docs/adr/0030-provider-diagnostics.md) D2)
- **MUST NOT** construct services directly inside views or view models; inject via `@Environment(\.appContainer)` or initializer parameters
- **MUST NOT** duplicate code across platforms, targets or packages; use the [shared homes](#shared-code) and shared extensions
- **MUST NOT** suppress Swift warnings without documented justification
- **MUST NOT** use `any` without explicit justification (`any <Service>Protocol` in `AppContainer` is justified: it is the abstraction boundary)
- **MUST NOT** implement backward compatibility; remove legacy APIs completely when modernizing
- **MUST NOT** hardcode bundle identifiers or team IDs; use xcconfig

### Shared code

Grep these before you add a constant, helper, fixture or script function. Add a new shared item to the narrowest home that covers all its users, and list it here.

| Concern | Shared home |
|---|---|
| Provider call timeout | `ProviderChannelLimits` (`Source/Shared/Services/ProviderChannel/ProviderChannelClient.swift`) |
| Configuration services: serial calls, own-change window, display name, ownership, policy delivery retry, status settle | `SerialCalls`, `OwnChangeWindow`, `ConfigurationDisplayName`, `ConfigurationOwnership`, `PolicyDeliveryLimits`, `ConfigurationStatusSettle` (`Source/Shared/Services/ConfigurationCallSupport.swift`) |
| Provider and extension IDs from Info.plist | `SystemExtensionIdentifier.resolve(in:component:)`, `resolve(in:infoKey:)` |
| Unexpanded build setting check | `String.isUnexpandedBuildSetting` (`WardAxisCore`) |
| Owner-only file modes | `PrivateFileMode` (`WardAxisPolicy`) |
| Bounded, no-follow file read | `BoundedFileReader` (`WardAxisPolicy`) |
| Owner-only file replace and removal, without a flush | `PrivateFileWriter` (`WardAxisPolicy`) |
| URL filter App Group file, withdrawal marker, key, container lookup and read | `URLFilterPolicyLocation`, `URLFilterPolicyReader.readAppGroup(of:)` (`WardAxisPolicy`) |
| Version check and private record of the accepted policy (URL filter and Safari extensions) | `URLFilterPolicyReader.adopt`, `URLFilterAcceptedPolicy.privateRecordURL()` (`WardAxisPolicy`) |
| Safari extension messages, served policy text, status file read and update | `SafariRulesRequest`, `SafariServedPolicy`, `SafariRulesStatus` (`WardAxisPolicy`) |
| Date with time to the minute | `FormatStyle.dayAndTime` (`Source/Shared/Extensions/Foundation/Date+Format.swift`) |
| Field grammars (bundle ID, team ID, tokens) | `FieldRules` (`WardAxisCore`) |
| DNS wire values and limits | `DNSWireBits`, `DNSHeader` constants (`DNSMessage.swift`), `DNSLimits` (`WardAxisDNS`) |
| Policy fixtures, temporary directories | `WardAxisPolicyTestSupport`: `PolicyRule.fixture`, `PolicyFlow.fixture`, `TemporaryDirectory`; inside the `WardAxisPolicy` tests `PolicyTestFixtures.swift` (`Workspace`, `testPolicy`, `hostMatch`, `denyAds`, `denying(hostCount:)`, `denying(_:revision:)`, `compiled`, `fileNumber(of:)`, `posixPermissions(of:)`) |
| Management test doubles | `WardAxisManagementTestSupport` |
| DNS wire test builders | `DNSWireBuilder` (`Packages/WardAxisDNS/Tests/WardAxisDNSTests/`) |
| App test bundles | `TemporaryBundle` (`Tests/UnitTests/Core/`) |
| UI test helpers (mode, launch, waits, URL filter switch, Safari extension switch, system prompts, Safari outcome) | `DeviceCheckSupport` (`Tests/UITests/`) |
| Host script helpers (`die`, `stop_recording`, `build_tool`, `resolve_suite`, `use_placeholder_pir`, `port_in_use`, `port_owner`, `lan_address`, `vm_window`), the check group names, `UTM_APP`, `LOCAL_XCCONFIG`, `PIR_PORT` and `VM_PASSWORD_SERVICE` | `scripts/lib/host.sh` |
| Which VM and device checks a changed file needs | `groups_for` in `scripts/lib/changed-checks.sh` |
| What a run needs before it starts | `scripts/preflight.sh` |
| Clicks and questions on the VM's screen (`decide`, with its self-test) | `scripts/vm/vm-operator.sh` |
| VM script helpers | `scripts/vm/lib.sh` |

---

## Dependency Injection

`AppContainer` ([`Source/Shared/Core/Container/AppContainer.swift`](Source/Shared/Core/Container/AppContainer.swift)) owns every long-lived service. `Application.init` creates it once and puts it into the SwiftUI environment.

| Slot | Protocol | Production implementation | Mock |
|---|---|---|---|
| `alertManager` | `AlertManagerProtocol` | `AlertManager` | `MockAlertManager` |
| `logReaderService` | `LogReaderServiceProtocol` | `LogReaderService` | `MockLogReaderService` |
| `hapticFeedback` | `HapticFeedbackServiceProtocol` | `HapticFeedbackService` (no-op off iOS) | `MockHapticFeedbackService` |
| `telemetry` | `TelemetryServiceProtocol` (`WardAxisTelemetry`) | `TelemetryService` (drops every event without consent) | `MockTelemetryService` |
| `configurationService` | `ConfigurationServiceProtocol` (`WardAxisManagement`) | `ConfigurationService.live(bundle:identityProvider:)` with `NoClientIdentityProvider` | `MockConfigurationService` |
| `systemExtensionService` | `SystemExtensionServiceProtocol` | `SystemExtensionService(bundle:component: .networkFilter)` (macOS NetworkFilter; fails as unsupported elsewhere; `openApprovalSettings()` opens Login Items & Extensions and changes nothing, [ADR 0029](docs/adr/0029-approval-status-recovery.md)) | `MockSystemExtensionService` |
| `filterConfigurationService` | `FilterConfigurationServiceProtocol` | `FilterConfigurationService(bundle:policyDocument:)` (macOS `NEFilterManager`; fails as unsupported elsewhere; saves the policy document the provider runs on: none in Release, `DemoFilterPolicy` in DEBUG behind `-WardAxisDemoFilterPolicy`; `savePolicy()` updates an enabled configuration at tab load; [ADR 0026](docs/adr/0026-filter-configuration.md), [ADR 0027](docs/adr/0027-content-filter-provider.md) D2, [ADR 0028](docs/adr/0028-filter-policy-updates.md) D4) | `MockFilterConfigurationService` |
| `dnsProxyExtensionService` | `SystemExtensionServiceProtocol` | `SystemExtensionService(bundle:component: .dnsProxy)` (macOS DNSProxy; the same rules as `systemExtensionService`; [ADR 0032](docs/adr/0032-dns-proxy-lifecycle.md) D1) | `MockSystemExtensionService` |
| `dnsProxyConfigurationService` | `DNSProxyConfigurationServiceProtocol` | `DNSProxyConfigurationService(bundle:policyDocument:preferences:policyClient:)` (macOS `NEDNSProxyManager` behind `DNSProxyPreferencesProtocol`; own provider only, a foreign configuration is only removable; saves the same policy document as the filter in `providerConfiguration`, `savePolicy()` updates an enabled configuration at tab load; after each save into the own enabled configuration and each `setEnabled(true)` it sends the document to the provider through `DNSProxyPolicyClient` from its own task (one XPC call, 2 s, both ends check the peer's code-signing requirement; 6 tries over about 30 s while the provider is not running or does not answer; an empty document before it removes its own enabled configuration; a failed delivery leaves the save done); fails as unsupported elsewhere; [ADR 0032](docs/adr/0032-dns-proxy-lifecycle.md) D2, [ADR 0033](docs/adr/0033-dns-domain-policy.md) D6, D6b) | `MockDNSProxyConfigurationService` |
| `urlFilterConfiguration` | `URLFilterConfigurationServiceProtocol` | `URLFilterConfigurationService(bundle:policyDocument:policyStore:manager:)` (macOS and iOS `NEURLFilterManager` behind `URLFilterManagerProtocol`; fails as unsupported on tvOS; validates the PIR server address (https only in Release) and token from Info.plist before any system call, saves with `shouldFailClosed` and a 2,700 s prefilter interval, own provider only, a foreign configuration is only removable; stores the policy document through `URLFilterPolicyStore` (App Group `URLFilter/policy.json`, `0600`, read and replaced without following a link; a refused document is never written, `policyRefused`; the file is deleted only by `remove()`, which leaves the `withdrawn` marker for the Safari extension; `SafariRulesNotifier` tells Safari on macOS after each change, [ADR 0043](docs/adr/0043-safari-rule-updates.md)) and resets the PIR cache when it changed; `configurationUnchanged` on save is success; [ADR 0038](docs/adr/0038-url-filter.md) D3, D4) | `MockURLFilterConfigurationService` |
| `packetTunnelConfiguration` | `PacketTunnelConfigurationServiceProtocol` | `PacketTunnelConfigurationService(bundle:policyDocument:manager:)` (iOS and tvOS `NETunnelProviderManager` behind `TunnelManagerProtocol`; fails as unsupported on macOS; own provider only (`WAPacketTunnelBundleIdentifier`), a foreign configuration is only removable; saves the policy document in `providerConfiguration` with connect on demand, and while the tunnel runs sends a changed document with `sendProviderMessage` (one-byte apply outcome; a missed delivery leaves the save done); a declined VPN prompt is `permissionDenied`; [ADR 0040](docs/adr/0040-packet-tunnel-dns-filter.md) D5–D7) | `MockPacketTunnelConfigurationService` |
| `decisionEvents` | `DecisionEventServiceProtocol` | `DecisionEventService(source:)` (no source in Release; `DemoDecisionEventSource` in DEBUG; [ADR 0024](docs/adr/0024-decision-explanations.md)) | `MockDecisionEventService` |
| `providerDiagnostics` | `ProviderDiagnosticsServiceProtocol` | `ProviderDiagnosticsService(bundle:)` (macOS NetworkFilter; one read-only XPC call over the extension's Mach service with a 2 s timeout; both ends check the peer's code-signing requirement; fails as unsupported elsewhere) | `MockProviderDiagnosticsService` |
| `safariRulesStatus` | `SafariRulesStatusServiceProtocol` | `SafariRulesStatusService.appGroup(in:)` (macOS and iOS; reads the Safari extension's `URLFilter/safari-status.json` through `SafariRulesStatus.load(from:)`, at most 4 KiB; not reported on tvOS; for display only, because any App Group member can forge it; `isExtensionEnabled()` asks the system through `SFSafariExtensionManager`, unknown before iOS 26.2; [ADR 0044](docs/adr/0044-safari-rule-status.md) D4, D6) | `MockSafariRulesStatusService` |
| `consent` | `ConsentServiceProtocol` | `ConsentStore.live(bundle:)` (one record per `ConsentComponent` in `Application Support/<bundle ID>/Consent/consent.json`, Caches on tvOS; `0600`, read through `BoundedFileReader` at most 4 KiB, anything unreadable, of another schema or an older `copyRevision` reads as no consent; every activation goes through `ConsentGateModel`; [ADR 0041](docs/adr/0041-consent-activation.md)) | `MockConsentService` |

### Reading services from a view

```swift
@Environment(\.appContainer) private var container

Button(L.Common.done) {
    container.hapticFeedback.playSelection()
}
```

### Adding a service

1. Define a `Sendable` protocol. Put it in a `WardAxis*` package when an extension or the agent needs it too.
2. Add the concrete implementation next to the protocol.
3. Add a mock in `Source/Shared/Mocks/`, guarded by `#if DEBUG`. Package seams get their doubles in the `WardAxisManagementTestSupport` product.
4. Add a stored property and an initializer parameter to `AppContainer`.
5. Wire it in `production()`, `preview()`, `testing()` and both branches of `placeholder()`.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#dependency-injection-with-appcontainer).

---

## Core Commands

Every CLI `xcodebuild` call needs `-skipPackagePluginValidation`. The `WardAxisManagementAPI` package generates its client and server code with the OpenAPIGenerator build plugin, and `xcodebuild` refuses an untrusted plugin without the flag. Xcode asks once in the UI instead. The flag trusts every build plugin in the package graph, so always pair it with `-onlyUsePackageVersionsFromResolvedFile`. The trust then covers only the reviewed versions pinned in `WardAxis.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. Never pass either flag on a build of an untrusted fork.

```bash
# Build and test the app on macOS
xcodebuild -project WardAxis.xcodeproj -scheme WardAxis -configuration Debug \
  -destination 'platform=macOS' \
  -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile test

# Same on a simulator (list names with: xcrun simctl list devices available)
xcodebuild -project WardAxis.xcodeproj -scheme WardAxis -configuration Debug \
  -destination 'platform=iOS Simulator,name=<iPhone simulator>' \
  -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile test
xcodebuild -project WardAxis.xcodeproj -scheme WardAxis -configuration Debug \
  -destination 'platform=tvOS Simulator,name=<Apple TV simulator>' \
  -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile test

# Package suites (the Xcode scheme does not run them)
(cd Packages/WardAxisCore && swift test)
(cd Packages/WardAxisPolicy && swift test)
(cd Packages/WardAxisFilter && swift test)
(cd Packages/WardAxisDNS && swift test)
(cd Packages/WardAxisTelemetry && swift test)
(cd Packages/WardAxisManagement && swift test)
(cd Packages/WardAxisManagementAPI && swift test)

# Safari extension background script (Node built-ins only, no npm package)
node --test 'Tests/SafariExtension/*.test.mjs'

# Portable packages on Linux, in Docker (ADR 0034)
scripts/portable-check.sh

# Server suites
(cd Server && swift test)

# Format
swiftformat .

# Device checks with screen recording and screenshot comparison (ADR 0039)
scripts/device/device-check.sh --device <UDID> [--suite changed|all|NAME[,NAME]] [--accept]
scripts/vm/run-recorded.sh --auto [--suite changed|all|GROUP[,GROUP]] [--accept]   # macOS VM, no person
scripts/preflight.sh vm --auto   # or: device <UDID> [SUITES], mac; what a person must do first
```

The `SwiftFormat` build phase of the `WardAxis` target runs `scripts/formatter.py` in Xcode GUI builds only. It exits at once in an `xcodebuild` run. `.swiftformat` sets `--header ignore` and `--disable headerFileName`, so the formatter never changes a file header.

### Quality Gates (run before PR)

```bash
swiftformat . \
  && xcodebuild -project WardAxis.xcodeproj -scheme WardAxis -configuration Debug \
       -destination 'platform=macOS' \
       -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile test \
  && (cd Packages/WardAxisCore && swift test) \
  && (cd Packages/WardAxisPolicy && swift test) \
  && (cd Packages/WardAxisFilter && swift test) \
  && (cd Packages/WardAxisDNS && swift test) \
  && (cd Packages/WardAxisTelemetry && swift test) \
  && (cd Packages/WardAxisManagement && swift test) \
  && (cd Packages/WardAxisManagementAPI && swift test) \
  && node --test 'Tests/SafariExtension/*.test.mjs' \
  && scripts/portable-check.sh
```

Add `(cd Server && swift test)` when the change touches `Server/` or the contract. `.github/workflows/PullRequest.yml` runs the same checks for macOS, iOS and tvOS, but it stays disabled until after v1.0.0 (repository variable `CI_ENABLED`; [ADR 0007](docs/adr/0007-pull-request-ci.md)). Until then this local gate is the only gate.

### What a test request covers

| The user says | Runs |
|---|---|
| "test on vm", "test on iphone", "test on ipad", "test on tv" (in any wording) | Only the checks that the uncommitted files touch: `--suite changed`, the default of both runners |
| The same with "all", as in "test on vm all" | Every check: `--suite all` |

- `scripts/lib/changed-checks.sh vm|ios|tvos` shows the selection and the file behind each check. Commits are not part of it.
- Exit 3 means that no uncommitted file belongs to a check. Report "nothing to test" and name the "all" form. Never report it as a pass, and do not start the full check on your own.
- A path that the script does not know selects every check. When you add a product folder or file outside the known ones, add its row to `groups_for` and to the self-test in the same change, then run `scripts/lib/changed-checks.sh --self-test`.
- In the report, name the checks that ran, those the selection left out, and the changed files that no check covers.

### Test on the VM

When the user says "test on vm" or "test on vm all" (in any wording), run the macOS VM check with that [scope](#what-a-test-request-covers) yourself, at once and without asking. Do not hand the user in-VM steps, and do not write your own loaders: use the scripts in `scripts/vm/` ([docs/TEST-DEVICES.md](docs/TEST-DEVICES.md)). The request is consent to take over the screen for clicks in the VM. Type the VM test account password yourself when macOS asks for it in the VM; the user keeps it outside the repository. Never type any other password.

1. Run `scripts/lib/changed-checks.sh vm` first; with no `run` line there is nothing to test. Then run `scripts/vm/run-recorded.sh --auto` in the background (add `--suite all` for the full check). It runs the preflight, builds and serves the app, installs it in the VM, takes every step and writes the report ([ADR 0039](docs/adr/0039-device-check-automation.md) D7). When the preflight prints `TODO` lines, give them to the user in one message. Go to step 6 when the run ends. Use steps 2 to 5 only for a step that `vm-operator.sh` cannot take, and then fix its rule and self-test too.
2. Run the VM scripts over ssh through `scripts/vm/run-recorded.sh` without `--auto` in the background: it starts `scripts/vm/vm-ssh.sh start zsh -c 'curl -fsS http://192.168.64.1:8765/i -o i && zsh i --only <groups>'`, records the UTM window and saves a screenshot at each step. Then read with `vm-ssh.sh out` and answer with `vm-ssh.sh send` (Return) or `vm-ssh.sh send y`. If `vm-ssh.sh run true` fails, set ssh up once as in [docs/TEST-DEVICES.md](docs/TEST-DEVICES.md) step 3 (`vm-ssh.sh key` before `serve-build.sh`, then `curl -so s -x 192.168.64.1 x/s; zsh s` typed in the VM). With Accessibility, `run-checks.sh` takes the in-app steps itself and asks only for System Settings, macOS prompts and passwords; take those with Orca as below. Without ssh, type the commands of step 3 in the VM Terminal instead.
3. Drive the UTM window (`com.utmapp.UTM`, the window titled `macOS`) with Orca: `orca computer ... --app com.utmapp.UTM --window-id <id>`. Clicks need `--restore-window`. Type with one `press-key --key <char>` per character (`space` for a space). `type-text` arrives as "a", and `hotkey` and `paste-text` lose the modifier, so only unshifted characters reach the VM: no capitals, `:`, `_`, `|` or `>`. Scrolling in the VM is reversed: scroll up to move the content down, and down to move it up. Take a screenshot after each scroll to check where the content went.
4. Without ssh, in the VM Terminal, type `curl -so i -x 192.168.64.1 x/i; zsh i`. It runs the two commands that `serve-build.sh` prints: `install-build.sh`, then `run-checks.sh` with every step; add `--only <groups>` for the changed ones. To refresh only the scripts without reinstalling, type `curl -so v -x 192.168.64.1 x/vm-scripts.zip; ditto -x -k v .`.
5. Answer `run-checks.sh` one prompt at a time: do the step in the app or System Settings, which the script brings to the front, check a screenshot, then answer with `vm-ssh.sh send` (or, in the VM Terminal, click Terminal in the Dock and press Return or `y`/`n`). Never queue answers ahead. Resume with `run-recorded.sh --from N` and the same `--suite`; `vm/check-state.sh` reads the state at any time. When a step needs shifted input, make the script do it, as step 5 does for the demo policy launch.
6. Add a row to the results log in [docs/TEST-DEVICES.md](docs/TEST-DEVICES.md), stop `serve-build.sh` and any `vm-ssh.sh` session, and report the skipped and uncovered checks.

### Test on iPhone, iPad or Apple TV

When the user says "test on iphone", "test on ipad" or "test on tv", with or without "all" (in any wording), run `scripts/device/device-check.sh` on that device with that [scope](#what-a-test-request-covers) yourself, without asking ([docs/TEST-DEVICES.md](docs/TEST-DEVICES.md#automated-device-checks), [ADR 0039](docs/adr/0039-device-check-automation.md)). Find the UDID with `xcrun devicectl list devices`; never write it into the repository.

1. Without "all", pass no `--suite`. With "all", pass `--suite all`; on Apple TV it runs `tour` and `dns-tunnel`. The script runs `scripts/preflight.sh` first; give its `TODO` lines to the user in one message. The `url-filter` suite makes its own server settings and needs Docker; when it cannot run, the script runs the other suites, reports `url-filter` as not run and exits 1. The `safari` suite turns the WardAxis extension on in Safari's settings, and `url-filter` turns it off, so both can run in one call. Ask the user only when a suite reports that the switch did not change, as with a passcode.
2. When the report names a person step, such as the passcode at the first URL filter approval, ask the user to do it, then run the suite again.
3. Read `report.md` and the screenshots that failed or are new. Use `--accept` only after you have checked the new screenshots, or when the user asks.
4. Add a row to the results log with the run folder name, and report the failures, the new baselines and the skipped checks.

---

## Project Structure

### Xcode project

- `WardAxis.xcodeproj` uses the Xcode 26.4+ JSON project format: the project file is `WardAxis.xcodeproj/project.xcproj`.
- Schemes `WardAxis` (App Store), `WardAxisLab` (lab-only, macOS, configuration `Lab`, Developer ID; see [docs/LAB.md](docs/LAB.md)) and `WardAxisDeviceChecks` (Debug UI tests on lab devices, test plan `deviceChecks.xctestplan`; [ADR 0039](docs/adr/0039-device-check-automation.md)). Targets `WardAxis` (one multiplatform app: macOS, iOS/iPadOS, tvOS), the embedded shells `NetworkFilter`, `TransparentProxy`, `DNSProxy`, `URLFilter`, `PacketTunnel`, `SafariWebExtension`, `MailExtension`, `Agent` ([ADR 0005](docs/adr/0005-extension-shells.md)), `UnitTests`, `UITests`. Test plan: `WardAxis.xcodeproj/testPlan.xctestplan`.
- `Source/`, `Resources/`, `Configurations/`, `Tests/`, each `Extensions/<Target>/` and `Services/Agent/` are synchronized folders.
- A new embedded bundle needs an amendment to ADR 0005 first: `EmbeddedBundlesTests` and `scripts/verify-entitlements.py` (`EXPECTED_NESTED`) accept only the reviewed set.

### Source code

- **`Source/Shared/`** - Cross-platform code
  - Entry point: `Application.swift`
  - Core: `Core/Container/` (`AppContainer`), `Core/Error/` (`AppError`)
  - Views: `Views/RootView.swift` (root view, tab container)
  - Features: `Features/<Name>/`, view and view model side by side. Folders: Consent (`ConsentView`, `ConsentGateModel`, `ConsentReviewBanner`: the gate in front of every activation and the review of a configuration on without consent; `ConsentSettingsModel` and `ProtectionWithdrawal`: **Withdraw Consent** in Settings; [ADR 0041](docs/adr/0041-consent-activation.md)), Decisions, Help, Home, Logs, URLFilter (macOS and iOS tab; [ADR 0038](docs/adr/0038-url-filter.md)), PacketTunnel (iOS and tvOS DNS Protection tab; [ADR 0040](docs/adr/0040-packet-tunnel-dns-filter.md)), NetworkFilter (macOS tab; [ADR 0025](docs/adr/0025-system-extension-lifecycle.md)), DNSProxy (macOS DNS Protection tab; [ADR 0032](docs/adr/0032-dns-proxy-lifecycle.md)), SystemExtension (`SystemExtensionLifecycleModel`, shared by both tabs), Settings, Splash
  - Navigation: `Navigation/` (`AppCoordinator`, `Route`, `RoutePresentation`, `RouteResolver`, `InitialTabLaunchArgument`: DEBUG `-WardAxisInitialTab <tab>` opens the app on that tab for the VM checks)
  - Services: `Services/Alert/` (`AlertManager`, `AlertManagerProtocol`, `InAppAlert`), `Services/Consent/` (`ConsentServiceProtocol`, `ConsentComponent`, `ConsentStore`; [ADR 0041](docs/adr/0041-consent-activation.md)), `Services/SystemExtension/` (`SystemExtensionService`, `SystemExtensionIdentifier`, `SystemExtensionComponent`; [ADR 0006](docs/adr/0006-debug-system-extension-activation.md), [ADR 0025](docs/adr/0025-system-extension-lifecycle.md)), `Services/FilterConfiguration/` (`FilterConfigurationService`; [ADR 0026](docs/adr/0026-filter-configuration.md)), `Services/DNSProxyConfiguration/` (`DNSProxyConfigurationService`; [ADR 0032](docs/adr/0032-dns-proxy-lifecycle.md)), `Services/ConfigurationCallSupport.swift` (`SerialCalls`, `OwnChangeWindow`), `Services/DecisionEvents/` (`DecisionEventService`; [ADR 0024](docs/adr/0024-decision-explanations.md)), `Services/ProviderChannel/` (`ProviderChannelClient`, the one app-side XPC call path to an extension: endpoint, requirement before `resume()`, timeout, `ExchangeGate`, `XPCPeerFailure`; the service name and requirement come from `ProviderChannel` in `WardAxisFilter`), `Services/ProviderDiagnostics/` (`ProviderDiagnosticsService`; [ADR 0030](docs/adr/0030-provider-diagnostics.md)), `Services/DNSProxyPolicy/` (`DNSProxyPolicyClient`; sends the policy document to the DNSProxy extension; [ADR 0033](docs/adr/0033-dns-domain-policy.md) D6b), `Services/SafariRules/` (`SafariRulesNotifier`; tells the Safari extension on macOS to check for new rules, without data and only while Safari runs; [ADR 0043](docs/adr/0043-safari-rule-updates.md); `SafariRulesStatusService`; reads what the extension reports; [ADR 0044](docs/adr/0044-safari-rule-status.md)), `Services/URLFilterConfiguration/` (`URLFilterConfigurationService`, `URLFilterManagerProtocol`, `SystemURLFilterManager`, `URLFilterPIRSettings`, `URLFilterPolicyStore`, `URLFilterPolicyCoverage`; [ADR 0038](docs/adr/0038-url-filter.md)), `Services/PacketTunnelConfiguration/` (`PacketTunnelConfigurationService`, `TunnelManagerProtocol`, `SystemTunnelManager`; [ADR 0040](docs/adr/0040-packet-tunnel-dns-filter.md))
  - Mocks: `Mocks/` (`DemoDecisionEventSource`, `DemoFilterPolicy` (DEBUG curl deny policy behind `-WardAxisDemoFilterPolicy`; the same policy at revision 4 with upstream resolver `1.1.1.1:53` behind `-WardAxisDemoUpstreamResolver`; revision 5 with resolvers `192.0.2.1:53` (unreachable) then `1.1.1.1:53` behind `-WardAxisDemoFailoverResolver`; revision 6 with only `192.0.2.1:53` behind `-WardAxisDemoUnreachableResolver`; a refused document behind `-WardAxisDemoRefusedFilterPolicy`; revision 7 with host rules only, denying `blocked.wardaxis.test` and `example.net`, behind `-WardAxisDemoLookupProbe`, which also shows the DEBUG lookup check of the DNS Protection tab, `DemoLookupProbe`), `MockConfigurationService`, `MockConsentService`, `MockDecisionEventService`, `MockDNSProxyConfigurationService`, `MockDNSProxyPreferences`, `MockDNSProxyPolicyClient`, `MockFilterConfigurationService`, `MockLogReaderService`, `MockPacketTunnelConfigurationService`, `MockProviderDiagnosticsService`, `MockSafariRulesNotifier`, `MockSafariRulesStatusService`, `MockSystemExtensionService`, `MockTelemetryService`, `MockTunnelManager`, `MockURLFilterConfigurationService`, `MockURLFilterManager`, `MockURLFilterPolicyStore`). `MockAlertManager` and `MockHapticFeedbackService` sit next to their implementations
  - Logger UI and log reading: `Logger/` (`Models/`, `Service/`, `UI/`). The `Log` API itself is in the `WardAxisTelemetry` package
  - Design system: `Design/` (`Topology`, `Typography`, `Font+Custom`, `Buttons/`); controls in `Controls/`
  - Accessibility: `Accessibility/` (`AccessibilityModifiers`, `AccessibilityIdentifiers`, `AccessibilityAnnouncer`, `HapticFeedbackService`)
  - Localization: `Localization/LocalizedStrings.swift` (the `L` enum)
  - Other: `Extensions/Foundation/`, `Extensions/SwiftUI/`, `ViewModifiers/`, `Helpers/` (`SizeClassAdaptiveView`), `Closure/`
- **`Source/iOS/`** - iOS-only view modifiers (keyboard)
- **`Source/macOS/`** - AppKit and macOS-only extensions (`NSWindow` titlebar, `NSScreen`, keyboard type)

### Local packages (`Packages/`)

| Package | Products | Content |
|---|---|---|
| `WardAxisCore` | `WardAxisCore`, `WardAxisCoreSynthetic` | Versioned event and application identity schemas, decision explanations, the schema envelope, `SchemaCodec` and field rules, source protocols; synthetic sources ([ADR 0011](docs/adr/0011-versioned-schemas.md)) |
| `WardAxisPolicy` | `WardAxisPolicy`, `WardAxisPolicyTestSupport` | Versioned `SecurityPolicy` and `PolicyRule` models, `PolicySourceProtocol`, application identity matching ([ADR 0016](docs/adr/0016-application-identity-matching.md)), host name matching ([ADR 0017](docs/adr/0017-host-name-matching.md)), CIDR network matching ([ADR 0018](docs/adr/0018-cidr-network-matching.md)), transport and port matching ([ADR 0020](docs/adr/0020-transport-port-matching.md)), priority-based rule resolution ([ADR 0021](docs/adr/0021-priority-rule-resolution.md)), compiled policy snapshots with last-known-good and replay refusal ([ADR 0022](docs/adr/0022-policy-snapshots.md)), audit-only policies and rules ([ADR 0023](docs/adr/0023-audit-only-mode.md)), decision explanations and the audit verdict buffer ([ADR 0024](docs/adr/0024-decision-explanations.md)), `ProviderPolicyDocument` and `ProviderPolicyLoader` (the provider configuration policy shared by the filter and the DNS proxy; the audit baseline when none is saved; nothing, so everything is denied, when the saved one is refused), the DNS label converter `FlowHost.observed(dnsLabels:)` ([ADR 0033](docs/adr/0033-dns-domain-policy.md) D1, D2); the optional upstream DNS resolver list `SecurityPolicy.dnsResolvers` of `DNSResolverEndpoint` (canonical IP literal and port, at most 3; [ADR 0036](docs/adr/0036-upstream-resolver-configuration.md)); the URL filter types ([ADR 0038](docs/adr/0038-url-filter.md)): `URLFilterKeywords` (the one compiler from a policy to the blocked host names, shared by the extension and the server database tool), `URLFilterPrefilter` (the Bloom filter the system probes, byte-equal to Apple's `SwiftBloomFilter`), `URLFilterPolicyReader` (bounded read and validation of the App Group file, and `decide(for:accepted:existingTag:recordStorable:)`, the pure replay, downgrade and deletion check that never refuses into an empty or thrown prefilter while an accepted policy is known) with `URLFilterPolicyLocation`, `URLFilterAcceptedPolicy` (the extension's private record of the highest accepted revision, tag and document, from which it serves the accepted policy when it refuses a document), `BoundedFileReader` (no-follow, non-blocking, regular-file-only read from one descriptor); `SafariBlockingRules` (the Safari block rules, built on `URLFilterKeywords`, at most 30,000 or refused) and `SafariRulesReply` (the native handler's JSON answer) ([ADR 0042](docs/adr/0042-safari-blocking-rules.md)); `SafariRulesStatus` (the Safari extension's typed status for the app: served revision, rule count, overflow, install result; no host) ([ADR 0044](docs/adr/0044-safari-rule-status.md)); `FixturePolicySource` for tests ([ADR 0015](docs/adr/0015-policy-schema.md)) |
| `WardAxisFilter` | `WardAxisFilter` | The macOS content filter decision path: `FlowDecider` (one store call per flow), `FilterFlowObservation` (flow fields by the ADR 0017 D3 and ADR 0018 D3 contract), `AuditTokenIdentityResolver` and `SignatureClaims` (audit-token identity, platform and team claims checked against Apple-anchored requirements, bounded per-process cache), `FilterLifecycle` (start, live update and stop of the provider; an older revision is refused, a removed policy resets to the baseline), `ProviderDiagnostics` and `ProviderChannel` (the provider's state and last error, served read-only over XPC to the app only; `ProviderChannelComponent` also names the DNSProxy service, whose `ProviderChannelListener.dnsProxy` takes one `apply` of a policy document of at most 64 KiB from the app, ADR 0033 D6b) ([ADR 0027](docs/adr/0027-content-filter-provider.md), [ADR 0028](docs/adr/0028-filter-policy-updates.md), [ADR 0030](docs/adr/0030-provider-diagnostics.md)) |
| `WardAxisDNS` | `WardAxisDNS`, `WardAxisDNSPolicy` | Bounded DNS wire-format parser shared by the macOS DNS proxy and the tvOS packet tunnel: `DNSMessage(wire:)` with typed, content-free `DNSParseError`s, byte and count budgets before allocation, backward-only compression pointers, strict RDATA lengths, at most one question, flat name storage; `DNSFuzzEntry` for libFuzzer ([ADR 0031](docs/adr/0031-dns-wire-parsing.md)); `DNSStreamFramer` (bounded TCP length framing), `DNSExchangeCheck` (query and answer matching), `DNSQueryAdmission`, `DNSProxyLimits` and the flow bookkeeping (`DNSFlowRegistry`, `DNSFlowTracker`, `DNSExchangeBudget`, `DNSOpenQueryTable`, `withDeadline`, `withRetries`) for the DNS proxy ([ADR 0032](docs/adr/0032-dns-proxy-lifecycle.md) D5, [ADR 0037](docs/adr/0037-dns-timeout-retry.md)); `DNSExchangeCheck.query` (the one strict admission: opcode 0, class IN, one question; returns `DNSAdmittedQuery`) and `DNSBlockedResponse` (NXDOMAIN with EDE 15); `DNSAnswerCache` (bounded TTL answer cache keyed by resolver and case-folded question, served by patching the stored bytes; [ADR 0035](docs/adr/0035-dns-answer-cache.md)); the exchange check also requires an A or AAAA answer to fit its question: only the asked type and CNAMEs on the alias chain, and their DNAME and RRSIG records (ADR 0035 D7). Product `WardAxisDNSPolicy` (depends on `WardAxisPolicy`, and on `WardAxisCore` for the document size bound): `DNSQueryDecider` (takes the application as `FlowApplication`; decides the question and every CNAME target of an answer), `DNSQueryDecision` (one application and policy snapshot per query; `upstreamChoice` is the configured resolver list from that snapshot, [ADR 0036](docs/adr/0036-upstream-resolver-configuration.md), [ADR 0037](docs/adr/0037-dns-timeout-retry.md)), `DNSAnswerPath` (the policy, cache, exchange check, store and alias order shared by the UDP and TCP relays), `DNSPolicyLifecycle` ([ADR 0033](docs/adr/0033-dns-domain-policy.md), [ADR 0035](docs/adr/0035-dns-answer-cache.md) D5), `DNSPolicyInbox` (carries the app's policy document from the XPC listener to the current provider session, one call at a time, at most 8 in line), `DNSPolicyStore` (the provider's last decided document, `policy.json`, 0600) and `DNSPolicyLifecycle.start(from:)`/`apply(_:persistingTo:)` (ADR 0033 D6b); `DNSUpstreamConnection` (the UDP and TCP upstream exchange shared by the DNS proxy and the packet tunnel, behind `#if canImport(Network)`) and `DNSNetworkResolvers` (the network resolver list of the packet tunnel: canonical literals, never the tunnel's own addresses or loopback, at most 3). In `WardAxisDNS`: `DNSTunnelDatagram` and `DNSTunnelAddresses` (bounded IPv4, IPv6 and UDP parsing and reply building for the packet tunnel; no fragments or extension headers; [ADR 0040](docs/adr/0040-packet-tunnel-dns-filter.md) D2) |
| `WardAxisTelemetry` | `WardAxisTelemetry` | `Log` facade over `os.Logger`, file sink, `TelemetryService` (opt-in) |
| `WardAxisManagement` | `WardAxisManagement`, `WardAxisManagementTestSupport` | Server endpoint configuration, configuration feed and its typed read, client identity, Keychain storage |
| `WardAxisManagementAPI` | `WardAxisAPIClient`, `WardAxisAPIServer`, `WardAxisAPIContract`, `WardAxisAPIFixtures` | OpenAPI contract and generated code; hand-written stream path, close codes, frame bounds and error codes shared by server and client ([ADR 0019](docs/adr/0019-shared-api-contract-constants.md)); golden frames |

### Other folders

- **`Extensions/`** - One folder per extension shell: provider or handler, `Info.plist` (the Safari extension also has `Resources/manifest.json`). `NetworkFilter` is no longer a shell: its `FilterDataProvider` decides flows through `WardAxisFilter` ([ADR 0027](docs/adr/0027-content-filter-provider.md)). `DNSProxy` is no longer a shell: its `DNSProxyProvider` decides each parsed query against the policy through `WardAxisDNSPolicy`, answers a blocked one with NXDOMAIN and passes the rest to the resolvers the policy configures, in order (else the one the app addressed, [ADR 0036](docs/adr/0036-upstream-resolver-configuration.md)), at most 3 tries in 5 s with SERVFAIL when they end ([ADR 0037](docs/adr/0037-dns-timeout-retry.md)) or answers it from the in-memory cache; an answer whose CNAME target policy denies becomes NXDOMAIN ([ADR 0032](docs/adr/0032-dns-proxy-lifecycle.md), [ADR 0033](docs/adr/0033-dns-domain-policy.md), [ADR 0035](docs/adr/0035-dns-answer-cache.md)). `URLFilter` is no longer a shell: its `URLFilterControlProvider` builds the Bloom prefilter of the policy the app saved in the App Group, refuses a document that is invalid, older than the highest revision it accepted or deleted, and then serves the policy it last accepted from a private copy in its own container; it never throws for a refused document, because iOS stops and restarts the filter on a throw ([ADR 0038](docs/adr/0038-url-filter.md) D3). `SafariWebExtension` is no longer a shell: its handler answers one exact native request with the block rules of the App Group policy, and `Resources/background.js` checks them and replaces the installed rules in one call when it starts; a missing or refused document keeps the installed rules; three permissions, no host access ([ADR 0042](docs/adr/0042-safari-blocking-rules.md)). The script also checks every minute (`alarms`) and, on macOS, when `SafariRulesNotifier` pushes a message without data; the handler refuses a policy older than the one in its private record, and the app's `withdrawn` marker clears the rules ([ADR 0043](docs/adr/0043-safari-rule-updates.md)). After an update the script reads the rules back and reports the result, and the handler writes the status file that the URL Filter tab shows ([ADR 0044](docs/adr/0044-safari-rule-status.md)). `PacketTunnel` is no longer a shell: on iOS and tvOS it routes only its own DNS server address (`198.18.0.2`, `fd77:6172:6461:1::2`, `matchDomains = [""]`), parses each UDP query with `DNSTunnelDatagram`, decides it through `WardAxisDNSPolicy` with an unknown application, and forwards an allowed one to the policy's resolvers or else to the network's resolvers read through libresolv (SERVFAIL when none); its policy comes from `providerConfiguration` and app messages, and its last decided document stays in its own container ([ADR 0040](docs/adr/0040-packet-tunnel-dns-filter.md))
- **`Services/Agent/`** - macOS login item shell
- **`AppStore/`** - App Store listing in the `asc` layout (metadata, screenshots, changelog), publishing steps and open submission items; see [AppStore/README.md](AppStore/README.md)
- **`Resources/`** - `AppIcon.icon` (iOS, macOS), `AppIconTV.xcassets` (tvOS Brand Assets), `Assets.xcassets`, `Colors.xcassets`, `Localizable.xcstrings`, `InfoPlist.xcstrings`, `Info.plist`, `PrivacyInfo.xcprivacy`
- **`Configurations/`** - `base.xcconfig`, `debug.xcconfig`, `release.xcconfig`, `sign.xcconfig`, `app/`, `extensions/` (one file per shell target), `tests/`, `Entitlements/` (one entitlements file per target and SDK; [ADR 0004](docs/adr/0004-network-extension-entitlements.md), [ADR 0005](docs/adr/0005-extension-shells.md))
- **`Tests/UnitTests/`** - Swift Testing suites: `Core/`, `Features/Consent/`, `Features/Decisions/`, `Features/DNSProxy/`, `Features/NetworkFilter/`, `Features/Settings/`, `Features/SystemExtension/`, `Logger/`, `Navigation/`
- **`Tests/UITests/`** - XCUITest: `LaunchUITests` (gate), and `AppTourUITests`, `URLFilterDeviceUITests`, `SafariRulesDeviceUITests` and `DNSTunnelDeviceUITests` with `DeviceCheckSupport`, which skip unless `WARDAXIS_DEVICE_CHECKS` is set (ADR 0039)
- **`Tests/SafariExtension/`** - Node tests of the Safari background script; not in the Xcode project
- **`scripts/lib/`** - `host.sh` (shared by the Mac-side scripts), `changed-checks.sh` (which checks the uncommitted files need; [ADR 0039](docs/adr/0039-device-check-automation.md) D6)
- **`scripts/preflight.sh`** - lists what a person must do before a VM, device or macOS UI test run
- **`scripts/vm/`** - checks that run in the macOS VM (`run-checks.sh` and its helpers) and the Mac side: `run-recorded.sh`, `vm-operator.sh`, `screen-text.swift`, `serve-build.sh`, `vm-ssh.sh` ([ADR 0039](docs/adr/0039-device-check-automation.md) D7)
- **`scripts/device/`** - `device-check.sh` (iPhone, iPad, Apple TV; suites `tour`, `url-filter`, `dns-tunnel`, `safari`; `changed` by default, or `all`), `compare-screens.swift` (text and pixel comparison), `expectations.json`; output in the gitignored `.device-checks/`
- **`Server/`** - Management server (Hummingbird 2, PostgreSQL); see [Server/README.md](Server/README.md)
- **`Agents/`** - Linux and Windows agent placeholders: SwiftPM executables that link the portable packages and exit with a failure; not in the Xcode project ([Agents/README.md](Agents/README.md), [ADR 0034](docs/adr/0034-cross-platform-readiness.md))

- **MUST** add every new test file to the test target's membership list. The `Tests` folder entry in `WardAxis.xcodeproj/project.xcproj` has a `membership-exceptions` list per target (`UnitTests`, `UITests`). A file missing from that list compiles into no target, and its tests never run, without any error.

---

## Quick Find Commands

```bash
# Find a SwiftUI view
rg -n "struct .*: View" Source/Shared

# List the navigation routes
rg -n "^\s+case " Source/Shared/Navigation/Route.swift

# Find @MainActor usage
rg -n "@MainActor" Source/

# List log calls, to review their privacy labels
rg -n "logger\.(debug|info|warning|error)\(" Source Packages/*/Sources
```

---

## Security Guidelines

### Secrets Management

- **NEVER** commit tokens, API keys, certificates or private keys
- **NEVER** log matched content, credentials or PII. An unlabeled `Log` message is `.private`; pass `privacy: .public` only for a fixed string
- Keep secrets in the Keychain only (`KeychainItemStore`, data protection keychain, `AfterFirstUnlockThisDeviceOnly`, not synchronizable)
- Keep build-time values in `.xcconfig` files

### Signing

- `APP_BUNDLE_ID` in `Configurations/base.xcconfig` is `com.agnidia.wardaxis`. Test bundles add `.tests` and `.uitests`. The `Lab` configuration moves it to `com.agnidia.wardaxis.lab`; no App Store bundle ID contains the `lab` segment ([ADR 0003](docs/adr/0003-lab-build-signing.md)).
- `DEVELOPMENT_TEAM` in `Configurations/sign.xcconfig` is an individual development team until the Agnidia organization enrollment at the start of Phase 5 (ORG-001, issue #192).
- Every new target takes its bundle ID from a `*_BUNDLE_ID` setting in `Configurations/base.xcconfig` and its App Group and Keychain group membership from [ADR 0002](docs/adr/0002-app-store-signing-identifiers.md) D5. List the private Keychain group first.
- Run `python3 -I scripts/verify-entitlements.py <archive>` on every archive before an App Store upload; never upload one that fails.

### Safe Operations

- Review bash commands before execution
- Confirm before: `git push --force`, `rm -rf`, any destructive operation

---

## Git Workflow

- Branch from `master`: `<type>/<issue>-<slug>`, for example `chore/5-wardaxis-project-setup`
- Use Conventional Commits; prefix the issue number when there is one, for example `#1 chore(github): Add issue forms and security policy`
- Run the quality gate locally before you open a PR
- After a branch is merged, remove its Docker data: the `wardaxis-pir` image, the pinned `swift` image that `scripts/portable-check.sh` pulls (5.5 GB), the branch's `wardaxis-portable-<branch>` volume (`docker volume ls --filter name=wardaxis-portable`) and the `wardaxis_default` network when no container uses it. Name each item; never run `docker system prune` or another prune, because other projects share this Docker

---

## Platform-Specific Notes

### Supported Platforms

| Platform | Min Version | Notes |
|----------|-------------|-------|
| iOS / iPadOS | 26.0 | Full feature set, haptics |
| macOS | 26.0 | App Sandbox and Hardened Runtime on; AppKit extensions in `Source/macOS/` |
| tvOS | 26.0 | Focus-based navigation; haptics are a no-op; the log viewer is a placeholder |
| Linux | Swift 6.4 (`swift:6.4-noble`) | Placeholder until after v1.0.0; the packages build and pass their tests ([roadmap phase 7](roadmap/07-linux-windows.md)) |
| Windows | Swift 6.4 | Placeholder until after v1.0.0; Core, Policy and DNS build |

Deployment targets live in `Configurations/base.xcconfig` (`*_DEPLOYMENT_TARGET`). The project has no watchOS or visionOS target.

### Platform Abstractions

Use extensions in `Source/Shared/Extensions/` for cross-platform compatibility.

---

## Claude Code Tooling (optional)

These skills, agents, and commands come from Claude Code plugins. Other agents can ignore this section.

### Critical Skills (Use Proactively)

| Skill | Usage |
|-------|-------|
| `apple-developer:skills` | Swift 6 language reference, SwiftUI/AppKit framework docs, concurrency patterns. **Use for all Swift syntax, API, and concurrency questions.** |

### Recommended Agents

| Task | Agent | When to Use |
|------|-------|-------------|
| General Apple development | `apple-developer:apple-developer` | Entry point for all Apple ecosystem work |
| Architecture decisions | `apple-developer:apple-architector` | Pattern selection, structure review |
| iOS/iPadOS features | `apple-developer:ios-developer` | SwiftUI, UIKit integration |
| macOS features | `apple-developer:macos-developer` | AppKit, MenuBarExtra, desktop patterns |
| tvOS features | `apple-developer:tvos-developer` | Focus Engine, Siri Remote |
| Security review | `apple-developer:security-auditor` | Keychain, entitlements, ATS, sandbox |
| Localization | `apple-developer:localizator` | String Catalogs (.xcstrings), i18n |

### Recommended Commands

| Command | Purpose |
|---------|---------|
| `/apple-developer:review-code` | Comprehensive code review |
| `/apple-developer:debug` | Triage and root-cause an error |
| `/apple-developer:fix-refactor` | Refactor using clean code / SOLID |
| `/apple-developer:gen-docs` | Generate DocC documentation |
| `/apple-developer:analyze-localization` | Analyze localization coverage |
