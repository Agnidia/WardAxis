# Architecture

WardAxis is one multiplatform SwiftUI app (macOS, iOS/iPadOS, tvOS) plus local SwiftPM packages and a management server. The app uses three patterns:

1. **Coordinator** for navigation (`AppCoordinator`)
2. **`@Observable`** for state (no `ObservableObject`)
3. **DI container** for services (`AppContainer`)

Logic that an extension or the future agent must share lives in the `WardAxis*` packages, not in the app target.

---

## Layer diagram

```
        ┌────────────────────────────────────────────────┐
        │        Features (SwiftUI views + VMs)          │
        │  RootView, HomeView, SettingsView, ...         │
        └───────────────┬────────────────────────────────┘
                        │ reads via @Environment
                        ▼
        ┌───────────────────────┐  ┌──────────────────────┐
        │  AppCoordinator       │  │  RouteResolver       │
        │  @Observable          │◀─│  Route → View        │
        │  navigation state     │  │  (no state)          │
        └───────────┬───────────┘  └──────────────────────┘
                    │
                    ▼
        ┌────────────────────────────────────────────────┐
        │           AppContainer   @Observable           │
        │  alertManager · logReaderService ·             │
        │  hapticFeedback · telemetry ·                  │
        │  configurationService · systemExtensionService │
        │  decisionEvents                                │
        └───────────────┬────────────────────────────────┘
                        │ each slot is a Sendable protocol
                        ▼
   ┌──────────────────────────┐   ┌───────────────────────────────┐
   │ App services             │   │ Packages                      │
   │ AlertManager             │   │ WardAxisTelemetry             │
   │ LogReaderService         │   │ WardAxisManagement            │
   │ HapticFeedbackService    │   │   └─ WardAxisManagementAPI    │
   │ DecisionEventService     │   │ WardAxisPolicy                │
   │                          │   │   └─ WardAxisCore             │
   └──────────────────────────┘   └───────────────────────────────┘
```

Every arrow points down. Views do not reach into services they do not own. Services do not know which view called them.

---

## Coordinator pattern

[`Source/Shared/Navigation/AppCoordinator.swift`](../Source/Shared/Navigation/AppCoordinator.swift) holds all navigation state. It does not build views.

| State | Purpose |
|---|---|
| `navigationPath` | Push path of the Home tab |
| `settingsNavigationPath` | Push path of the Settings tab |
| `selectedTab` | `.home` or `.settings` |
| `presentedSheet`, `presentedFullScreenCover` | Modal routes |
| `appPhase` | `.splash` or `.main` |
| `tabsWithUnsavedChanges`, `blockedTabSwitch` | A tab with unsaved changes holds a tab switch until it confirms |

Main methods: `navigate(to:presentation:)`, `push(_:in:)`, `pop(in:)`, `popToRoot(in:)`, `present(_:)`, `presentFullScreen(_:)`, `dismiss()`, `switchTab(to:)`, `completeSplash()`, `reset()`, `handleDeepLink(_:)`.

`Route` ([`Route.swift`](../Source/Shared/Navigation/Route.swift)) is a pure value:

```swift
enum Route: Hashable, Sendable {
    case home
    case decisions
    case networkFilter
    case settings
    case help
    case logs
    case providerDiagnostics
}
```

`Route.id` is `String(reflecting: self)`, for `.sheet(item:)` and `.fullScreenCover(item:)`.

| Concern | File | Rule |
|---|---|---|
| Presentation policy | [`RoutePresentation.swift`](../Source/Shared/Navigation/RoutePresentation.swift) | `defaultPresentation`: `.settings` is a sheet, all others push. Callers can override it at `navigate(to:presentation:)` |
| View construction | [`RouteResolver.swift`](../Source/Shared/Navigation/RouteResolver.swift) | The only place that maps a `Route` to a view |
| Deep links | `AppCoordinator.handleDeepLink(_:)` | Registered `APP_URL_SCHEME`; navigation-only Home, Help and Settings URLs, handled during splash and main content. Other URL components fail closed ([ADR 0012](adr/0012-bounded-client-processing.md)) |

Call site:

```swift
@Environment(\.coordinator) private var coordinator

Button(L.Settings.title) {
    coordinator.navigate(to: .settings)
}
```

`RootView` shows `SplashView` in `.splash` and the tab view in `.main`. The tab view sends selection changes through `switchTab(to:)`, so a tab with unsaved changes can hold the switch.

---

## State with `@Observable`

Do not use `ObservableObject` or `@Published`. Every observable type uses `@Observable`:

```swift
@MainActor @Observable
final class AlertManager: AlertManagerProtocol {
    private(set) var currentAlert: InAppAlert?
    func show(_ alert: InAppAlert) { ... }
    func dismiss() { ... }
}
```

`@Observable` works with plain `var` properties and takes part in SwiftUI invalidation when a view body reads them. With `@MainActor` it satisfies Swift 6 strict concurrency.

---

## Dependency injection with `AppContainer`

[`AppContainer`](../Source/Shared/Core/Container/AppContainer.swift) owns every long-lived service. `Application.init` creates it once:

```swift
@main
struct Application: App {
    @State private var coordinator = AppCoordinator()
    @State private var container: AppContainer
    @Environment(\.scenePhase) private var scenePhase

    init() {
#if DEBUG
        Log.configure(for: .debug)
#else
        Log.configure(for: .release)
#endif
        _container = State(initialValue: AppContainer.production())
    }

    var body: some Scene {
        WindowGroup {
            RootView(coordinator: coordinator)
                .environment(\.appContainer, container)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            container.configurationService.sceneDidChange(isForeground: phase != .background)
        }
    }
}
```

| Factory | Use | Implementations |
|---|---|---|
| `AppContainer.production()` | The app | Real services |
| `AppContainer.preview(configurationService:)` | SwiftUI previews (DEBUG) | Mocks; pass a `MockConfigurationService` to show a configuration |
| `AppContainer.testing()` | Unit tests (DEBUG) | Mocks |
| `AppContainer.placeholder()` | Default value of `@Environment(\.appContainer)` | DEBUG: `testing()`. Release: real services that never connect (no server URL, no cache, no identity) |

The `appContainer` environment value is non-optional. Mocks live in the app target, not the test target, so previews can use them. Previews sit under `#if PREVIEW_DEBUG`, which is defined exactly when `DEBUG` is, so a preview can always reach the DEBUG-only mocks and `preview()`.

### Why a container instead of singletons?

`AGENTS.md` forbids the Singleton pattern. The container gives one place to look up a service, swap implementations for tests, and reason about lifetime. The recorded singleton is `FileLogHandler.shared` (see the [Logger README](../Source/Shared/Logger/README.md)). The NetworkFilter extension builds its graph in `main.swift` and hands the provider its one dependency through a write-once slot, because NetworkExtension creates the provider with `init()` ([ADR 0030](adr/0030-provider-diagnostics.md) D2).

---

## Service convention

Each service is a `Sendable` protocol, a concrete type and a mock.

| Where the service lives | Use when | Example |
|---|---|---|
| `Source/Shared/Services/<Name>/` | Only the app uses it | `AlertManagerProtocol`, `AlertManager`, `InAppAlert` |
| A `WardAxis*` package | An extension or the agent needs it too | `ConfigurationServiceProtocol` in `WardAxisManagement` |

`AppContainer` stores each one as `any <Name>Protocol`, so call sites depend on the abstraction. App mocks are in `Source/Shared/Mocks/`, except `MockAlertManager` and `MockHapticFeedbackService`, which sit next to their implementations. Package doubles are in the `WardAxisManagementTestSupport` product.

---

## Packages

| Package | Products | Depends on | Content |
|---|---|---|---|
| `WardAxisCore` | `WardAxisCore`, `WardAxisCoreSynthetic` | none | Versioned event and application identity schemas, the envelope, `SchemaCodec`, `BoundedJSON`, field rules, source protocols; seeded synthetic sources. See [Schemas](#schemas) |
| `WardAxisPolicy` | `WardAxisPolicy`, `WardAxisPolicyTestSupport` | `WardAxisCore` | Versioned policy and rule models, `PolicySourceProtocol`, compiled snapshots and their store, audit-only mode; `FixturePolicySource` for tests. See [Schemas](#schemas) |
| `WardAxisFilter` | `WardAxisFilter` | `WardAxisCore`, `WardAxisPolicy`, `WardAxisTelemetry` | The macOS content filter decision path: flow fields, audit-token identity with Apple-anchored platform and team claims and a bounded per-process cache, the start policy (audit baseline when none is saved, deny all when the saved one is refused), live policy updates (`FilterLifecycle`), and the one decision call of `handleNewFlow` ([ADR 0027](adr/0027-content-filter-provider.md), [ADR 0028](adr/0028-filter-policy-updates.md)); the provider diagnostics record, its recorder and the read-only XPC channel to the app, with a code-signing requirement on each side (TB2, [ADR 0030](adr/0030-provider-diagnostics.md)); `AuditVerdictDrain` and `WriteOnceSlot`, which both providers share |
| `WardAxisDNS` | `WardAxisDNS` | none | The DNS wire-format parser that the macOS `DNSProxy` and the tvOS `PacketTunnel` will share: byte and count budgets before allocation, backward-only compression pointers, exact RDATA lengths, at most one question, flat name storage, no trailing bytes, and a closed `DNSParseError` that carries no message content; `DNSFuzzEntry` is the libFuzzer entry point (TB10, [ADR 0031](adr/0031-dns-wire-parsing.md)). Evidence: `DNSMessageParsingTests`, `DNSMalformedInputTests`, `DNSParserFuzzTests` |
| `WardAxisTelemetry` | `WardAxisTelemetry` | none | `Log` over `os.Logger`, categories, signposter, file sink, `TelemetryService`. See [LOGGING.md](LOGGING.md) |
| `WardAxisManagementAPI` | `WardAxisAPIClient`, `WardAxisAPIServer`, `WardAxisAPIContract`, `WardAxisAPIFixtures` | swift-openapi-generator, swift-openapi-runtime | The OpenAPI contract and the code generated from it; the hand-written stream path, close codes, frame bounds and error codes that the server and the client share ([ADR 0019](adr/0019-shared-api-contract-constants.md)); golden configuration frames for tests |
| `WardAxisManagement` | `WardAxisManagement`, `WardAxisManagementTestSupport` | `WardAxisCore`, `WardAxisTelemetry`, `WardAxisAPIClient` | Endpoint configuration, configuration feed, client identity, Keychain storage |

Each package has its own `swift test` suite. The Xcode scheme does not run them; see [TESTING.md](TESTING.md#package-tests).

The canonical contract is `Packages/WardAxisManagementAPI/Sources/WardAxisAPIServer/openapi.yaml`. The client target's `openapi.yaml` is a symlink to it. The contract declares one operation, `GET /config/stream`, with the `mutualTLS` security scheme, under the server URL `/v1`.

---

## Endpoint configuration

`APIConfiguration` (`WardAxisManagement/Endpoint/`) gives the validated server base URL.

| Step | Source | Rule |
|---|---|---|
| Host | `API_BASE_URL` build setting → `APIBaseURL` key in `Resources/Info.plist` | Debug: `http://127.0.0.1:8080` (`Configurations/app/app-debug.xcconfig`). Release: `https://api.invalid` placeholder (`app-release.xcconfig`) |
| Scheme | `APIConfiguration.resolve(rawValue:requiresHTTPS:)` | `https` always. `http` only to a loopback host and only when `requiresHTTPS` is `false` (DEBUG) |
| Refused parts | Same | Credentials, query, fragment, and any path other than `/` |
| Path prefix | The contract's `servers` URL | `/v1`; the spec is its only source |

`APIConfigurationError` holds no part of the value, so it is safe to log.

`APIRedirectRefusal` is a `URLSessionTaskDelegate` that refuses every HTTP redirect, so a 3xx cannot replay a request or the client identity to another host. No app code uses it yet.

---

## Configuration feed

`ConfigurationService` (`WardAxisManagement/Feed/`) keeps the live configuration from the server's `GET /v1/config/stream` WebSocket and keeps the last good copy on disk.

Trust boundary: the TLS handshake. The device authenticates with its TLS client certificate only. The service sends no `Authorization` header and no other credential.

| Part | Role |
|---|---|
| `ConfigurationServiceProtocol` | `configuration`, `isIdentityRejected`, `enrollmentDidChange(to:)`, `sceneDidChange(isForeground:)`; `AnyObject`, `Sendable` |
| `ConfigurationService` | `@MainActor @Observable`; one connection loop; follows the enrollment state and the scene phase |
| `EnrollmentState` | `.restoring`, `.unenrolled`, `.enrolled(EnrollmentID)` |
| `ClientIdentityProvider` | `KeychainClientIdentityProvider(label:accessGroup:)` reads a `SecIdentity` by label from the data protection keychain. `NoClientIdentityProvider` returns `nil` |
| `ConfigurationStreamRequest` | Builds the upgrade request. Only `https`, sent as `wss`, for every host and build |
| `ConfigurationStreamTransport` / `URLSessionWebSocketTransport` | One ephemeral `URLSession` per connection |
| `ConfigurationCloseRoute` | The only place that names close codes |
| `ReconnectBackoff` | The delay before every reconnect |
| `ConfigurationFrameDecoder` / `ConfigurationLimits` | Decode a frame with the generated `ConfigMessage`; refuse an oversize or deep payload first |
| `ConfigurationCacheProtocol` / `FileConfigurationCache` / `NoConfigurationCache` | Offline copy; `NoConfigurationCache` keeps nothing |
| `ManagedConfiguration` | `version` (`Int64`) and `values` (`[String: ConfigurationValue]`). `document(_:forKey:)` reads one value as a typed schema document; nothing reads `values` as rules |

### Current state in the app

| Input | Value today | Effect |
|---|---|---|
| Identity provider | `NoClientIdentityProvider` in `AppContainer.production()` | No enrollment flow exists yet, so the feed never connects |
| Enrollment | `RootView.onAppear` reports `.unenrolled` | The service also deletes a cache left by an earlier enrollment |
| Scene | `Application` forwards `scenePhase` | Background closes the connection; foreground reconnects |
| Base URL in Debug | `http://127.0.0.1:8080` | `ConfigurationStreamRequest` refuses cleartext, so the feed stays idle in Debug too |

### Transport

| Challenge or frame | Handling |
|---|---|
| Server trust | `performDefaultHandling`: system evaluation, ATS rules included |
| Client certificate | The device `ClientIdentity` credential |
| Any other challenge (for example HTTP Basic) | Cancelled |
| Binary frame | Dropped; the contract sends text frames only |
| Message size | `maximumMessageSize` is 256 KiB |
| Queue | Eight events; overflow terminates the stream and reconnects after backoff for a snapshot |

### Close routing

| Signal | Route | Action |
|---|---|---|
| Client certificate rejected, close `1008`, handshake `401` or `403` | `identityRejected` | Stop. `isIdentityRejected` becomes `true` until the enrollment changes |
| Close `1000`, `1001`, `1011` | `reconnect` | Reconnect for a new snapshot after the backoff delay |
| Any other close code (for example `1013`), other handshake status, connection failure | `backOff` | Reconnect after the backoff delay |

### Reconnect rule

- Delay: base 1 s, doubled each attempt, 60 s cap, full jitter, 250 ms floor.
- Every reconnect waits, so a server that repeats a close cannot cause a reconnect storm.
- Reset: only a heartbeat that follows the snapshot, on a connection open for at least 25 s.

### Frame limits

- At most 256 KiB per frame or cache file, nesting depth 32, and 1024 entries.
- `ConfigurationLimits.isWithinBounds` runs the strict `BoundedJSON` pre-scan (`WardAxisCore`) before any decode. It refuses NUL bytes, bad escapes, raw control bytes, mismatched brackets, data after the root object and a key repeated within an object. A looser scan would let the decoder see nesting that the scan missed.

### Cache rules

- Location: `<Application Support>/<bundle identifier>/Configuration/configuration.json`; under Caches on tvOS. A missing or unsafe bundle identifier gives `NoConfigurationCache`.
- File protection `completeUntilFirstUserAuthentication`, so a prewarmed launch can read it.
- The directory is excluded from backup, because the server can resend it.
- The file holds the schema version, the configuration version and the values. It has no credential field.
- The service applies the cached copy before the first network attempt. Unenrollment deletes it.
- One cache worker retains one active operation and the latest pending save. Deletion precedes pending loads and saves.
- A failed deletion blocks cache loads until a delete succeeds. See [ADR 0012](adr/0012-bounded-client-processing.md).

Evidence: `ConfigurationServiceTests`, `ConfigurationWireTests`, `ConfigurationCacheTests`, `ReconnectBackoffTests`, `ConfigurationContractTests` and `ConfigurationSchemaTests` in `Packages/WardAxisManagement/Tests/`.

---

## Schemas

The documents that cross a trust boundary are `SecurityEvent` and `ApplicationIdentity` in `WardAxisCore`, and `SecurityPolicy` in `WardAxisPolicy`. [ADR 0011](adr/0011-versioned-schemas.md) records the envelope and codec decisions; [ADR 0015](adr/0015-policy-schema.md) records the policy fields, [ADR 0016](adr/0016-application-identity-matching.md) how a rule matches an application and the unknown-identity fallback, [ADR 0017](adr/0017-host-name-matching.md) how a rule matches a host name, [ADR 0018](adr/0018-cidr-network-matching.md) how a rule matches a network, [ADR 0020](adr/0020-transport-port-matching.md) how a rule matches a transport and ports, [ADR 0021](adr/0021-priority-rule-resolution.md) how one rule is chosen among those that apply, and [ADR 0022](adr/0022-policy-snapshots.md) how a component compiles, replaces and keeps its active policy.

Trust boundary: every decode. A document comes from a peer that may be hostile (X5) or out of date.

```json
{"schema": "wardaxis.security-policy", "schemaVersion": 1, "body": {...}}
```

| Part | Role |
|---|---|
| `SchemaBody` | Protocol of a body: `schemaKind`, `supportedVersions`, `currentVersion`, `validate()` |
| `SchemaDocument` | The envelope |
| `SchemaCodec` | The only decode and encode path; a body's `init(from:)` refuses any other decoder. Refusals, in order: bounds and repeated keys, envelope, kind, version, shape, unknown field, validation |
| `SchemaError`, `SchemaViolation` | Typed refusals. Paths hold schema keys and indexes only, never input content |
| `BoundedJSON` | Iterative byte pre-scan: size, depth, strict JSON object, no repeated key. Shared with the configuration feed |
| `SchemaLimits` | 64 KiB, depth 16, 256 events per batch |
| `PolicyLimits` (`WardAxisPolicy`) | 256 rules; per rule 64 hosts, 64 networks, 32 port ranges; priority `0...10_000`; a reported flow host name of at most 1024 bytes; a reported flow address of at most 66 bytes; a reported flow port of at most 5 bytes |
| `SecurityPolicy`, `PolicyRule`, `PolicyMatch` (`WardAxisPolicy`) | Required `mode` (`enforce`, `audit`), `defaultAction`, rule `priority`, `enabled` and `audit`. A higher priority wins; array order has no meaning. A match names at least one criterion; networks are canonical CIDR |
| `ApplicationMatcher` | Pins a Team ID or a platform binary; a signing identifier alone is refused. An optional bundle ID narrows the match |
| `FlowApplication`, `ApplicationMatcher.evaluate(_:)` (`WardAxisPolicy`) | A flow's identity field by field, each known or unknown. Byte-exact match to `match`, `noMatch` or `unknown`; unknown identity applies a `deny` rule and never an `allow` rule ([ADR 0016](adr/0016-application-identity-matching.md)) |
| `FlowHost`, `PolicyMatch.evaluateHost(_:)` (`WardAxisPolicy`) | A flow's host name normalized to the policy form (case, one trailing dot, IDNA). Label-aware, byte-exact match; `*.` never matches its apex; an invalid A-label or a deviation character (ß, ς, ZWJ, ZWNJ) is malformed. A flow without a host name (connected by address, an IP literal in the network side's grammar, a provider with no name source) is no match; an unknown or malformed host, or a pattern that bypassed validation, applies a `deny` rule and never an `allow` rule; patterns are checked once per `PolicyMatch` ([ADR 0017](adr/0017-host-name-matching.md)) |
| `FlowAddress`, `IPNetwork`, `PolicyMatch.evaluateNetwork(_:)` (`WardAxisPolicy`) | A flow's address as bits, from bytes or strictly parsed text (no short, octal or hex IPv4). An IPv4-mapped address is IPv4. Networks compiled once per `PolicyMatch`; masked CIDR containment; a NAT64 well-known-prefix address is unknown to an IPv4 network; an IPv6 network never covers IPv4. A flow without an address is no match; an unparseable address or a pattern that bypassed validation applies a `deny` rule and never an `allow` rule ([ADR 0018](adr/0018-cidr-network-matching.md)) |
| `FlowPort`, `PolicyMatch.evaluateTransport(_:)`, `PolicyMatch.evaluatePort(_:)` (`WardAxisPolicy`) | A flow's port as a `UInt16`, from bits or canonical decimal text. Transport and inclusive port ranges are separate criteria joined with AND; a ports-only rule covers TCP and UDP. A flow that is neither TCP nor UDP, or has no port, is no match; an unknown transport or port, or a range that bypassed validation, applies a `deny` rule and never an `allow` rule ([ADR 0020](adr/0020-transport-port-matching.md)) |
| `PolicyFlow`, `PolicyRule.applies(to:)`, `SecurityPolicy.resolve(_:)`, `PolicyDecision` (`WardAxisPolicy`) | Every criterion of a rule joined with AND and applied by action once. Among the rules that apply: higher priority, then the more specific rule (static per rule: criteria count, host, network, ports), then a deny over an allow, then the lower identifier in byte order; else `defaultAction`. One pass, independent of array order. A criterion that excludes nothing earns no specificity; overlapping port ranges count once. A priority outside the range applies only as a deny; a policy over the rule limit is denied. Internal since [ADR 0023](adr/0023-audit-only-mode.md) D1, like the per-criterion helpers: a flow is decided through `PolicySnapshotStore.decide(_:)` ([ADR 0021](adr/0021-priority-rule-resolution.md)) |
| `PolicySnapshot`, `PolicySnapshotStore`, `PolicyPublishError` (`WardAxisPolicy`) | A snapshot is built only by compiling a policy: validated again, enabled rules sorted once in the resolution order, the first that applies decides. The store swaps a snapshot under a lock, after compiling outside it; an invalid update or a revision not above the active one is refused and the previous snapshot stays. No snapshot denies. The error carries schema paths and revisions only ([ADR 0022](adr/0022-policy-snapshots.md)) |
| `PolicyVerdict`, `PolicySnapshotStore.decide(_:)` (`WardAxisPolicy`) | The only public decision path. A verdict holds the recorded decision (every enabled rule, audit rules included), the enforced decision (rules not in audit), the snapshot `mode`, and the policy identifier and revision that decided (`nil` with no snapshot). `appliedAction` is `allow` in an `audit` policy and the enforced decision otherwise; an audit rule never changes it. The store calls its `onAuditOnly` closure outside the lock for each verdict whose recorded or enforce-mode action differs from the applied one. No snapshot gives an enforced deny, never audit, and no report. Holds no flow field ([ADR 0023](adr/0023-audit-only-mode.md)) |
| `ProcessReference` | PID and PID version, so a reused PID resolves to nothing |
| `SecurityEventSourceProtocol`, `ApplicationIdentityResolverProtocol`, `PolicySourceProtocol` (`WardAxisPolicy`) | The seams for real and synthetic sources |

`WardAxisCoreSynthetic` holds `SyntheticEventSource` (seeded, `synthetic` provenance only) and `SyntheticIdentityResolver`. `WardAxisPolicyTestSupport` holds `FixturePolicySource`. Link both from tests and previews only.

Evidence: `SchemaFixtureTests`, `SchemaBoundsTests`, `FieldRulesTests`, `ApplicationMatcherTests` and `SyntheticSourceTests` in `Packages/WardAxisCore/Tests/`; `PolicyFixtureTests`, `PolicyBoundsTests`, `ApplicationMatchingTests`, `HostMatchingTests`, `NetworkMatchingTests`, `TransportMatchingTests`, `RuleResolutionTests`, `PolicySnapshotTests` and `AuditModeTests` in `Packages/WardAxisPolicy/Tests/`; `FlowDeciderTests`, `FilterFlowObservationTests`, `AuditTokenIdentityResolverTests`, `SignatureClaimsTests`, `CodeSignatureLookupTests`, `ProviderDiagnosticsTests`, `ProviderDiagnosticsRecorderTests` and `ProviderChannelTests` in `Packages/WardAxisFilter/Tests/`; `ProviderPolicyLoaderTests` in `Packages/WardAxisPolicy/Tests/`.

---

## Secure storage

`WardAxisManagement/SecureStorage/` keeps one secret value per Keychain item. No app code uses it yet; it is the storage for the enrollment work.

| Part | Role |
|---|---|
| `SecurePayload` | `Codable`, `Sendable`, `Equatable` value to store |
| `SecureItemStoreProtocol<Value>` | Synchronous `load()`, `save(_:)`, `delete()` |
| `KeychainItemStore<Value>` | One generic-password item at a `KeychainItemLocation(service:account:accessGroup:)` |
| `UnavailableItemStore<Value>` | Keeps nothing |
| `SecureItemVault<Value>` | Actor; serializes store calls off the main actor and fences writes by generation |
| `ErasePendingMarkerProtocol` | `FileErasePendingMarker`, `VolatileErasePendingMarker` |

Keychain item attributes (from `KeychainQuery`):

| Attribute | Value | Why |
|---|---|---|
| Keychain | Data protection keychain (`kSecUseDataProtectionKeychain`) | The legacy macOS file keychain ignores the accessibility class |
| Accessibility | `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` | Background extensions can read it after the first unlock; never restored to another device |
| Synchronizable | `false` | Never synced through iCloud Keychain |
| Access group | `KeychainItemLocation.accessGroup`, or the process default when `nil` | The app and its extensions share one item |

Generation fencing: the caller gives every write and erase a generation from one increasing counter. A write at or below the highest erased generation is dropped. An older write does not replace a newer item. The final content depends only on which generations wrote and erased, not on call order.

Erase-pending marker: an empty file, `<Application Support>/<bundle identifier>/Vault/erase-pending` (under Caches on tvOS). The vault sets it before an erase deletes and clears it when a delete or a newer save covers the item. `resumePendingErase()` retries a persisted or in-memory erase. Marker operations throw; failed erasures suppress restores in memory. If marker persistence and deletion both fail, callers must report incomplete erasure and retry before restart ([ADR 0012](adr/0012-bounded-client-processing.md)). A missing or unsafe bundle identifier gives `VolatileErasePendingMarker`, which lasts for one process.

Evidence: `KeychainItemStoreTests` and `SecureItemVaultTests` in `Packages/WardAxisManagement/Tests/`.

---

## Telemetry

`TelemetryService` (`WardAxisTelemetry`) is opt-in. It reads consent on every event and drops the event without consent. The default consent closure returns `false`. `AppContainer.production()` uses `TelemetryService()`, so the app records nothing today. The Settings telemetry toggle stays off until telemetry has a sink; it is not one of the protection consents below.

`TelemetryEvent` cases (`screenViewed`, `tabSelected`, `actionTapped`) carry UI element names only. They never carry matched content, URLs, host names or file names.

---

## Consent before activation

Every protection that the app turns on needs the user's consent first ([ADR 0041](adr/0041-consent-activation.md)). `ConsentServiceProtocol` (`container.consent`) holds one record per `ConsentComponent`; `ConsentStore` keeps them in a bounded `0600` file in the app container and reads anything it did not write as no consent. Each tab sends its activation through `ConsentGateModel.perform(_:)`, which runs it only with consent or after **Allow** on `ConsentView`. Turning off and removal are never gated. A tab whose own configuration is on without consent shows `ConsentReviewBanner`. Each view model builds its own gate with its fixed component, and the gate follows `changes()` so a withdrawal in Settings reaches an open tab. **Withdraw Consent** in Settings (`ConsentSettingsModel`) removes the record, then `ProtectionWithdrawal` removes the configuration and, on macOS, deactivates the system extension when it is installed.

---

## App sandbox, entitlements and privacy manifest

| Item | Value | Source |
|---|---|---|
| App Sandbox | On | `ENABLE_APP_SANDBOX` in `Configurations/app/app.xcconfig` |
| Hardened Runtime | On | `ENABLE_HARDENED_RUNTIME` |
| User-selected files | Read-only | `ENABLE_USER_SELECTED_FILES` |
| Outgoing network | Allowed | `ENABLE_OUTGOING_NETWORK_CONNECTIONS` |
| App Group | `$(APP_GROUP_ID)`: team-prefixed on macOS, `group.` on iOS and tvOS | `Configurations/Entitlements/App-*.entitlements` |
| Keychain access groups | `$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)` first (default for writes), then `$(AppIdentifierPrefix)$(KEYCHAIN_SHARED_GROUP)` | `Configurations/Entitlements/App-*.entitlements` |
| NetworkExtension | macOS: `app-proxy-provider`, `content-filter-provider`, `dns-proxy`, `url-filter-provider`; iOS: `packet-tunnel-provider`, `url-filter-provider`; tvOS: `packet-tunnel-provider` ([ADR 0004](adr/0004-network-extension-entitlements.md)) | `Configurations/Entitlements/App-*.entitlements` |
| System extension install | macOS app only | `Configurations/Entitlements/App-macOS.entitlements` |
| Privacy manifest | One per bundle: no tracking, no collected data types, no required-reason API ([PRIVACY.md](PRIVACY.md#privacy-manifests), [ADR 0013](adr/0013-privacy-disclosures.md)) | `Resources/PrivacyInfo.xcprivacy`, `PrivacyInfo.xcprivacy` in each `Extensions/<Target>/` and `Services/Agent/` |
| Export compliance | `ITSAppUsesNonExemptEncryption` = `false` in every bundle: OS-provided or authentication-only encryption ([ADR 0014](adr/0014-export-compliance.md)) | `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption` in `Configurations/base.xcconfig` |

Bundle IDs, groups and group membership per component: [ADR 0002](adr/0002-app-store-signing-identifiers.md). `EntitlementsTests` checks the test host's signature on macOS; `scripts/verify-entitlements.py` checks every bundle of an archive.

---

## Server

The management back end is in `Server/`: Hummingbird 2 on PostgreSQL 18. The stack decision is [ADR 0001](adr/0001-swift-server-stack.md). Setup, variables and behaviour are in [Server/README.md](../Server/README.md).

| Route | Authentication | Note |
|---|---|---|
| `GET /v1/health` | None, or the device client certificate when `TLS_CLIENT_CA_PATH` is set | Database reachability |
| `GET /v1/config/stream` | TLS client certificate that chains to the device CA (`mutualTLS`) | Mounted only when `TLS_CLIENT_CA_PATH` is set |
| `GET /v1/docs`, `GET /v1/openapi.yaml` | None | Development only; production never mounts them |

The server has no user accounts. Administrator authentication is not built yet.

### Configuration flow

```
device certificate (device CA) ──► TLS handshake (mutual TLS)
                                        │
                     GET /v1/config/stream  (WebSocket, wss)
                                        │
              ConfigSnapshot ──► ConfigDelta …      ConfigHeartbeat every 30 s
                                        │
        close 1000 · 1001 · 1011 · 1013 ──► backoff ──► reconnect (new snapshot)
                                        │
                      last good copy ──► offline cache (file)
```

| Step | Server | App |
|---|---|---|
| Handshake | Requires a client certificate that chains to the device CA | Answers the client-certificate challenge with the device identity |
| Snapshot | First frame: current version and every entry | Decodes with `ConfigurationFrameDecoder`, then writes the cache |
| Delta | One frame per committed change; version + 1 each time | Applies it and updates the cache |
| Keep-alive | Heartbeat every 30 s; WebSocket ping every 45 s; no pong for 90 s closes with `1001` | Keeps one receive pending so the task answers pings |
| Lifetime | Closes with `1000` after 15 min, less a random 0 to 3 min | Reconnects after the backoff delay |
| Overload | More than 5 streams per certificate, or relay not ready in 10 s: `1013` | Backs off |
| Offline | None | Starts from the cached copy |

The full close table is in [Server/README.md](../Server/README.md#config-stream).

### TLS and ATS posture

| Surface | Posture | Evidence |
|---|---|---|
| Server listener | TLS 1.2 minimum with forward-secret AEAD suites. `production` (the default) refuses to start without a certificate chain and key | `ConfigurationTests`, `TLSListenerTests` (server) |
| Server config feed | Only with `TLS_CLIENT_CA_PATH`; every handshake must present a device certificate | `ConfigStreamMutualTLSTests` (server) |
| App feed | `wss` only, for every host and build | `ConfigurationWireTests` |
| App base URL, Release | `https` only | `APIConfigurationTests`, `Configurations/app/app-release.xcconfig` |
| App base URL, Debug | `http` to a loopback host is accepted; the feed still refuses it | `Configurations/app/app-debug.xcconfig` |
| App `Info.plist` | No ATS dictionary, no exception key | `HostConfigurationTests.noTransportSecurityException` (app unit tests) |

Check the source tree for an ATS exception. The command prints nothing when the posture holds:

```bash
grep -rnE '\b(NSAppTransportSecurity|NSAllowsArbitraryLoads|NSAllowsLocalNetworking|NSExceptionDomains)\b' Resources Configurations Source WardAxis.xcodeproj/project.xcproj
```

### Contract tests

| Suite | Checks | Command |
|---|---|---|
| `ContractRouteTests` | Each spec operation is mounted and answers per contract | `cd Server && swift test --filter ContractRouteTests` |
| `ConfigFrameContractTests` | Server encoder output for each golden frame equals the fixture | `cd Server && swift test --filter ConfigFrameContractTests` |
| `GoldenFrameFixtureTests` | Each fixture decodes to the generated `ConfigMessage` and re-encodes byte for byte | `cd Packages/WardAxisManagementAPI && swift test` |
| `ConfigurationContractTests` | The app decoder yields the same entries and version as each fixture | `cd Packages/WardAxisManagement && swift test` |

Golden frames: `config-frame-snapshot.json`, `config-frame-delta.json` and `config-frame-heartbeat.json` in `Packages/WardAxisManagementAPI/Sources/WardAxisAPIFixtures/Frames/`. `Packages/WardAxisManagementAPI/scripts/lint-openapi.sh` lints the contract with vacuum and reports breaking changes with oasdiff.

---

## Concurrency model

- **Swift 6 language mode** with `SWIFT_STRICT_CONCURRENCY = complete`; the packages set `swiftLanguageModes: [.v6]`.
- **`@MainActor`** on UI types: coordinator, view models, `AlertManager`, `ConfigurationService`.
- **`actor`** for serial off-main work: `LogReaderService`, `FileLogHandler`, `SecureItemVault`.
- **`Sendable`** on every value that crosses an actor boundary (`Route`, `AppError`, `ManagedConfiguration`).

---

## See also

- [PROJECT-STRUCTURE.md](PROJECT-STRUCTURE.md) - directory tour
- [FEATURE-DEVELOPMENT.md](FEATURE-DEVELOPMENT.md) - add a screen end to end
- [TESTING.md](TESTING.md) - `AppContainer.testing()`, mocks, package tests
- [ERROR-HANDLING.md](ERROR-HANDLING.md) - `AppError` and alerts
- [DESIGN.md](DESIGN.md) - design tokens
- [THREAT-MODEL.md](THREAT-MODEL.md) - scope, assets and trust boundaries
- [ADR template](adr/TEMPLATE.md)
- [ADR 0001: Swift server stack](adr/0001-swift-server-stack.md)
