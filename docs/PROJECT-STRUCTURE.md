# Project Structure

This document maps every top-level folder and the rules for it.

```
WardAxis/
├── Source/                  # App Swift sources
│   ├── Shared/              # Cross-platform code
│   ├── iOS/                 # iOS-only extensions
│   └── macOS/               # macOS-only extensions
├── Extensions/              # Extension shells, one folder per target
├── Services/Agent/          # macOS login item shell
├── AppStore/                # App Store listing (asc layout) and publishing steps
├── Packages/                # Local SwiftPM packages (WardAxis*)
├── Resources/               # Assets, plists, String Catalogs, entitlements
├── Configurations/          # xcconfig build settings
├── Tests/                   # App unit and UI tests
├── Server/                  # Management server (Hummingbird 2, PostgreSQL)
├── docs/                    # This documentation; docs/adr/ holds decisions, THREAT-MODEL.md the trust boundaries, PRIVACY.md the data inventory, privacy/ the policy source
├── roadmap/                 # Product roadmap by phase
├── scripts/                 # Tooling (formatter.py, verify-entitlements.py, ci-simulator.py, device/, vm/)
├── ci_scripts/              # Xcode Cloud hooks
├── .github/                 # Issue forms, security policy, PullRequest.yml (disabled until v1.0.0)
├── WardAxis.xcodeproj/      # Xcode project (JSON format, project.xcproj)
├── .swiftformat             # Format configuration
├── AGENTS.md                # Development rules for people and agents
├── CLAUDE.md                # Points to AGENTS.md
└── README.md
```

`WardAxis.xcodeproj/project.xcproj` is the Xcode 26.4+ JSON project file. `Source/`, `Resources/`, `Configurations/`, `Tests/`, each `Extensions/<Target>/` and `Services/Agent/` are synchronized folders:

| Folder | Membership |
|---|---|
| `Source/` | Every file joins the `WardAxis` target |
| `Resources/` | Only the files in the `WardAxis` inclusion list (asset catalogs, String Catalogs, privacy manifest) |
| `Tests/` | Only the files in the `UnitTests` or `UITests` inclusion list. Add each new test file there |
| `Extensions/<Target>/`, `Services/Agent/` | Every file joins the target of the same name, except `Info.plist` (read through `INFOPLIST_FILE`). Each folder has the bundle's own `PrivacyInfo.xcprivacy` ([ADR 0013](adr/0013-privacy-disclosures.md)) |
| `Configurations/` | No target; referenced by the project configurations |

---

## `Source/Shared/`

| Path | Purpose |
|---|---|
| `Application.swift` | `@main` entry. Configures `Log`, builds `AppContainer` and `AppCoordinator`, forwards the scene phase to the configuration feed |
| `Core/Container/` | `AppContainer` (dependency injection) |
| `Core/Error/` | `AppError` |
| `Navigation/` | `AppCoordinator`, `Route`, `RoutePresentation`, `RouteResolver` |
| `Views/` | `RootView.swift`: root view, splash-to-main switch, tab view |
| `Features/<Name>/` | View and view model side by side. Folders: `Decisions`, `Help`, `Home`, `Logs`, `NetworkFilter` (macOS tab, [ADR 0025](adr/0025-system-extension-lifecycle.md)), `DNSProxy` (macOS DNS Protection tab, [ADR 0032](adr/0032-dns-proxy-lifecycle.md)), `URLFilter` (macOS and iOS URL Filter tab, [ADR 0038](adr/0038-url-filter.md)), `PacketTunnel` (iOS and tvOS DNS Protection tab, with the DEBUG lookup check `DemoLookupProbe`, [ADR 0040](adr/0040-packet-tunnel-dns-filter.md)), `SystemExtension` (`SystemExtensionLifecycleModel`, the lifecycle both tabs share), `Settings`, `Splash` |
| `Services/Alert/` | `AlertManagerProtocol`, `AlertManager` (and `MockAlertManager`), `InAppAlert` |
| `Services/SystemExtension/` | `SystemExtensionServiceProtocol`, `SystemExtensionService`, `SystemExtensionIdentifier`, `SystemExtensionComponent` ([ADR 0006](adr/0006-debug-system-extension-activation.md), [ADR 0025](adr/0025-system-extension-lifecycle.md), [ADR 0032](adr/0032-dns-proxy-lifecycle.md) D1) |
| `Services/ConfigurationCallSupport.swift` | `SerialCalls`, `OwnChangeWindow`, shared by both network configuration services |
| `Services/FilterConfiguration/` | `FilterConfigurationServiceProtocol`, `FilterConfigurationService` (`NEFilterManager`, macOS; [ADR 0026](adr/0026-filter-configuration.md)) |
| `Services/DNSProxyConfiguration/` | `DNSProxyConfigurationServiceProtocol`, `DNSProxyConfigurationService` (`NEDNSProxyManager`, macOS; saves the policy document in `providerConfiguration`; [ADR 0032](adr/0032-dns-proxy-lifecycle.md) D2, [ADR 0033](adr/0033-dns-domain-policy.md) D6) |
| `Services/URLFilterConfiguration/` | `URLFilterConfigurationServiceProtocol`, `URLFilterConfigurationService` (`NEURLFilterManager` behind `URLFilterManagerProtocol`, macOS and iOS; validates the PIR settings first, fails closed; [ADR 0038](adr/0038-url-filter.md) D4), `URLFilterPIRSettings`, `URLFilterPolicyStore` (writes `URLFilter/policy.json` in the App Group, `0600`), `URLFilterPolicyCoverage` (counts for the screen) |
| `Services/DecisionEvents/` | `DecisionEventServiceProtocol`, `DecisionEventService` ([ADR 0024](adr/0024-decision-explanations.md)) |
| `Mocks/` | `DemoDecisionEventSource`, `DemoFilterPolicy`, `MockConfigurationService`, `MockDecisionEventService`, `MockFilterConfigurationService`, `MockLogReaderService`, `MockSystemExtensionService`, `MockTelemetryService`, `MockURLFilterConfigurationService`, `MockURLFilterManager`, `MockURLFilterPolicyStore` |
| `Logger/` | Log reading and viewer parts: `Models/` (`LogEntry`, `LogDateRange`), `Service/` (`LogReaderService`, `LogEntryParser`, `LogReaderError`), `UI/` (rows, filter bars, unavailable view). See the [Logger README](../Source/Shared/Logger/README.md) |
| `Localization/` | `LocalizedStrings.swift` (the `L` enum). Values live in `Resources/Localizable.xcstrings` |
| `Design/` | `Topology.swift` (tokens), `Typography.swift`, `Font+Custom.swift`, `Buttons/`. See [DESIGN.md](DESIGN.md) |
| `Controls/` | Shared controls (`AccentAlert`, `BannerAlert`, `AlertPresenter`, `FormTextField`, `SearchField`, `ToggleRow`, `TagPill`, …) |
| `Accessibility/` | `AccessibilityModifiers`, `AccessibilityIdentifiers`, `AccessibilityAnnouncer`, `HapticFeedbackService` (and its mock). See [ACCESSIBILITY.md](ACCESSIBILITY.md) |
| `Extensions/Foundation/`, `Extensions/SwiftUI/` | Shared extensions |
| `ViewModifiers/` | Reusable view modifiers (`ShimmerEffect`, keyboard, size) |
| `Helpers/` | `SizeClassAdaptiveView` |
| `Closure/` | `Closure+Default.swift` |

The `Log` API is not in `Source/`. It is in the `WardAxisTelemetry` package.

---

## `Source/iOS/` and `Source/macOS/`

Platform-specific extensions only. Before you add code here, check whether `Source/Shared/` with an `#if os(...)` or `#if canImport(...)` guard can hold it.

| Folder | Content |
|---|---|
| `Source/iOS/Extensions/ViewModifiers/` | Keyboard modifiers |
| `Source/macOS/Extensions/` | `NSWindow` titlebar, `NSScreen` frame, keyboard type |

---

## `Extensions/` and `Services/`

The embedded components ([ADR 0005](adr/0005-extension-shells.md)). Each one is a shell that refuses to work until its phase adds real logic. NetworkFilter (content filter, [ADR 0027](adr/0027-content-filter-provider.md)), URLFilter ([ADR 0038](adr/0038-url-filter.md)), PacketTunnel ([ADR 0040](adr/0040-packet-tunnel-dns-filter.md)), SafariWebExtension (block rules, [ADR 0042](adr/0042-safari-blocking-rules.md)) and DNSProxy (DNS proxy with domain policy and an answer cache, [ADR 0032](adr/0032-dns-proxy-lifecycle.md), [ADR 0033](adr/0033-dns-domain-policy.md), [ADR 0035](adr/0035-dns-answer-cache.md)) already have it.

| Folder | Target | Kind | Platforms |
|---|---|---|---|
| `Extensions/NetworkFilter/` | `NetworkFilter` | System extension (`NEFilterDataProvider`) | macOS |
| `Extensions/TransparentProxy/` | `TransparentProxy` | System extension (`NETransparentProxyProvider`) | macOS |
| `Extensions/DNSProxy/` | `DNSProxy` | System extension (`NEDNSProxyProvider`) | macOS |
| `Extensions/URLFilter/` | `URLFilter` | ExtensionKit extension (`NEURLFilterControlProvider`) | macOS, iOS |
| `Extensions/PacketTunnel/` | `PacketTunnel` | App extension (`NEPacketTunnelProvider`) | iOS, tvOS |
| `Extensions/SafariWebExtension/` | `SafariWebExtension` | Safari Web Extension; `Resources/manifest.json`, `Resources/background.js` | macOS, iOS |
| `Extensions/MailExtension/` | `MailExtension` | MailKit app extension | macOS |
| `Services/Agent/` | `Agent` | Login item app | macOS |

---

## `Packages/`

| Package | Targets | Tests |
|---|---|---|
| `WardAxisCore` | `WardAxisCore` (`Schema/`, `Event/`, `Identity/`, `Sources/`), `WardAxisCoreSynthetic` | `WardAxisCoreTests` (fixtures in `Fixtures/`) |
| `WardAxisPolicy` | `WardAxisPolicy`, `WardAxisPolicyTestSupport` | `WardAxisPolicyTests` (fixtures in `Fixtures/`) |
| `WardAxisFilter` | `WardAxisFilter` | `WardAxisFilterTests` |
| `WardAxisDNS` | `WardAxisDNS`, `WardAxisDNSPolicy` | `WardAxisDNSTests` (seeded fuzz pass), `WardAxisDNSPolicyTests` |
| `WardAxisTelemetry` | `WardAxisTelemetry` | `WardAxisTelemetryTests` |
| `WardAxisManagement` | `WardAxisManagement` (`Endpoint/`, `Feed/`, `Identity/`, `SecureStorage/`), `WardAxisManagementTestSupport` | `WardAxisManagementTests` |
| `WardAxisManagementAPI` | `WardAxisAPIClient`, `WardAxisAPIServer`, `WardAxisAPIContract`, `WardAxisAPIFixtures`; `scripts/lint-openapi.sh` | `WardAxisAPITests` |

The app target links `WardAxisTelemetry`, `WardAxisManagement`, `WardAxisPolicy` (also for the provider policy key) and `WardAxisFilter`. The `NetworkFilter` target links `WardAxisFilter`, `WardAxisPolicy`, `WardAxisCore` and `WardAxisTelemetry`. The `DNSProxy` target links `WardAxisDNS`, `WardAxisDNSPolicy`, `WardAxisPolicy`, `WardAxisFilter`, `WardAxisCore` and `WardAxisTelemetry` ([ADR 0032](adr/0032-dns-proxy-lifecycle.md), [ADR 0033](adr/0033-dns-domain-policy.md) D7). The `PacketTunnel` target links `WardAxisDNS`, `WardAxisDNSPolicy`, `WardAxisPolicy`, `WardAxisCore`, `WardAxisTelemetry` and libresolv ([ADR 0040](adr/0040-packet-tunnel-dns-filter.md)). The `SafariWebExtension` target links `WardAxisPolicy`, `WardAxisCore` and `WardAxisTelemetry` ([ADR 0042](adr/0042-safari-blocking-rules.md)). `WardAxisCoreSynthetic`, `WardAxisPolicyTestSupport`, `WardAxisManagementTestSupport` and `WardAxisAPIFixtures` are for test targets only. See [ARCHITECTURE.md](ARCHITECTURE.md#packages).

---

## `Resources/`

| File / folder | Purpose |
|---|---|
| `AppIcon.icon` | App icon for iOS and macOS (Icon Composer): five SVG layers in `Assets/` |
| `AppIconTV.xcassets/` | tvOS `Brand Assets`: layered app icon (Back, Middle, Front) and Top Shelf images, rendered from the `AppIcon.icon` layers |
| `Assets.xcassets/` | Images |
| `Colors.xcassets/` | Semantic color tokens (light and dark), including `AccentColor`. Never hardcode a color |
| `Localizable.xcstrings` | App String Catalog |
| `InfoPlist.xcstrings` | Localized `Info.plist` values |
| `Info.plist` | `APIBaseURL` (from `API_BASE_URL`), scene manifest |
| `PrivacyInfo.xcprivacy` | Privacy manifest |
| `Preview Content/` | Preview assets (development only) |

---

## `Configurations/`

Edit build settings here, not in the Xcode UI.

| File | Purpose |
|---|---|
| `base.xcconfig` | `APP_NAME`, `APP_BUNDLE_ID`, extension bundle IDs, `APP_GROUP_ID`, `KEYCHAIN_SHARED_GROUP`, supported platforms, deployment targets, `SWIFT_VERSION = 6`, strict concurrency, `ITSAppUsesNonExemptEncryption` for every bundle ([ADR 0014](adr/0014-export-compliance.md)) |
| `local.xcconfig` | Untracked, optional, included last by `base.xcconfig`: the URL filter PIR server address and token (`URL_FILTER_PIR_SERVER_URL`, `URL_FILTER_PIR_TOKEN`). Copy `local.xcconfig.example`; never commit it. `device-check.sh` writes and deletes its own when there is none |
| `debug.xcconfig` / `release.xcconfig` | Per-configuration flags (optimization, `DEBUG` condition) |
| `lab.xcconfig` | Lab-only `Lab` configuration on top of Release: `.lab` bundle-ID root, macOS only, `WARDAXIS_LAB`, manual Developer ID signing ([ADR 0003](adr/0003-lab-build-signing.md)) |
| `sign.xcconfig` | Signing style and the interim `DEVELOPMENT_TEAM` |
| `app/app.xcconfig` | App target: bundle ID, Info.plist, entitlements file per SDK, App Sandbox, Hardened Runtime |
| `app/app-debug.xcconfig` / `app/app-release.xcconfig` / `app/app-lab.xcconfig` | `API_BASE_URL` per configuration |
| `extensions/` | One file per shell target for Debug, Release and Lab: bundle ID, platforms, entitlements per SDK. `extension.xcconfig` holds the shared settings; in Lab the shells build unsigned and the lab app embeds none |
| `tests/` | `UnitTests` and `UITests` targets: bundle IDs, test host |
| `Entitlements/` | One entitlements file per target and SDK: App Sandbox (macOS), NetworkExtension provider types, `system-extension.install` (macOS app only), App Group, Keychain groups (private first, then shared). `App-Lab.entitlements` is the lab app's ([ADR 0004](adr/0004-network-extension-entitlements.md)) |
| `export/app-store.plist` | Export options for App Store Connect (automatic signing, no team ID) |
| `export/developer-id.plist` | Export options for the lab build (Developer ID, manual profile); never uploaded |

---

## `Tests/`

| Folder | Purpose |
|---|---|
| `Tests/UnitTests/Core/` | `AppContainer` factories; host app configuration (`Info.plist`, bundle ID); signed entitlements (macOS); embedded bundles |
| `Tests/UnitTests/Features/Decisions/` | `DecisionEventService`, `DecisionsViewModel` |
| `Tests/UnitTests/Features/DNSProxy/` | `DNSProxyViewModel` |
| `Tests/UnitTests/Features/NetworkFilter/` | `NetworkFilterViewModel` |
| `Tests/UnitTests/Features/SystemExtension/` | `SystemExtensionLifecycleModel` |
| `Tests/UnitTests/Features/URLFilter/` | `URLFilterViewModel` |
| `Tests/UnitTests/Features/Settings/` | `SettingsViewModel` |
| `Tests/UnitTests/Logger/` | Log parser, `LogReaderService`, `LogsViewerViewModel` |
| `Tests/UnitTests/Navigation/` | `AppCoordinator`, `RoutePresentation`, `RouteResolver` |
| `Tests/SafariExtension/` | Node tests of the Safari background script (`node --test`); not in the Xcode project |
| `Tests/UITests/` | XCUITest: launch and deep links (gate); `AppTourUITests`, `URLFilterDeviceUITests` and `DNSTunnelDeviceUITests`, which run only from the `WardAxisDeviceChecks` scheme ([ADR 0039](adr/0039-device-check-automation.md)) |

Package tests live in each package's `Tests/` folder. See [TESTING.md](TESTING.md).

---

## `Server/`

Swift package with the executable `Server` and the library `ServerCore`, plus `compose.yaml`, `Dockerfile` and `.env.example`. See [Server/README.md](../Server/README.md).

---

## `docs/`

Reference material. Update a doc in the same change as the behaviour it describes. Record security-relevant decisions in `docs/adr/`, and a new trust boundary, asset or out-of-scope item in `docs/THREAT-MODEL.md`.

---

## `scripts/` and `ci_scripts/`

| File | Purpose |
|---|---|
| `scripts/formatter.py` | Runs SwiftFormat on modified files (`--all`, `--check`, `--staged` options); called by the Xcode build phase |
| `scripts/verify-entitlements.py` | Checks the signed entitlements of every bundle in an archive or app; run before each App Store upload |
| `scripts/ci-simulator.py` | Prints the UDID of the newest available iOS or tvOS simulator for `PullRequest.yml`; fails when none exists |
| `scripts/vm/serve-build.sh` | Runs on the development Mac (`--build` builds first): serves the Debug build and the VM scripts on the UTM shared network only ([TEST-DEVICES.md](TEST-DEVICES.md#system-extension-approval-macos-vm)) |
| `scripts/vm/install-build.sh` | Runs in the test VM: verifies the build, removes the previous version with its extension and data, installs into `/Applications` |
| `scripts/vm/run-checks.sh` | Runs in the test VM: guides the extension and filter configuration steps and checks each one; prints a summary and a `CHECKPOINT` line per step; `--auto` asks `vm-operator.sh` instead of a person |
| `scripts/vm/run-recorded.sh` | Runs on the development Mac: starts the VM checks over ssh, records the UTM window, saves a screenshot per `CHECKPOINT` and compares them ([ADR 0039](adr/0039-device-check-automation.md)) |
| `scripts/vm/vm-operator.sh` | Runs on the development Mac: takes one System Settings, macOS prompt or Safari step in the VM window for `run-recorded.sh --auto`; `--self-test` ([ADR 0039](adr/0039-device-check-automation.md) D7) |
| `scripts/vm/screen-text.swift` | Reads the texts of a VM screenshot with their positions, and whether a switch is on, for `vm-operator.sh` |
| `scripts/preflight.sh` | Runs on the development Mac: lists what a person must do before a VM, device or macOS UI test run; changes nothing |
| `scripts/lib/changed-checks.sh` | Runs on the development Mac: names the VM groups and device suites that the uncommitted files touch; `--self-test` ([ADR 0039](adr/0039-device-check-automation.md) D6) |
| `scripts/device/device-check.sh` | Runs on the development Mac: UI test suites on a paired iPhone, iPad or Apple TV with screen recording, screenshot export, comparison and a report in `.device-checks/` ([TEST-DEVICES.md](TEST-DEVICES.md#automated-device-checks)) |
| `scripts/device/compare-screens.swift` | Compares named screenshots with the baseline: Vision text rules and a masked pixel diff from `expectations.json`; `--self-test` |
| `scripts/vm/check-state.sh` | Runs in the test VM: reports, and with `--extension`/`--filter` checks, the extension row and the saved network configuration of NetworkFilter or, with `--component dns`, DNSProxy |
| `scripts/vm/watch-cpu.sh` | Runs in the test VM: fails when the open app averages more CPU than a limit, which catches a busy loop |
| `scripts/vm/check-logs.sh` | Runs in the test VM: prints the filter log and fails when a line holds more than a fixed error name |
| `scripts/vm/collect-report.sh` | Runs in the test VM: writes a bug report file with the OS build, signature, extension rows, saved configurations and recent log; no UDID or private log values |
| `scripts/vm/cleanup.sh` | Runs in the test VM after the last check: removes the app, its extension, data and preferences, and the test scripts; lists any path still named after the app ID; exits 3 when only a restart is left |
| `scripts/vm/lib.sh` | Sourced by the VM scripts: the VM guard, bundle ID validation and the removal steps shared by `install-build.sh` and `cleanup.sh` |
| `ci_scripts/ci_post_clone.sh` | Xcode Cloud post-clone hook; resets the Xcode package-resolution defaults |
