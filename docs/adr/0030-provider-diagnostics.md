# ADR 0030: Provider diagnostics over a read-only XPC channel

## Status

Accepted on 2026-12-05 (NET-006, #27). The first slice of roadmap IPC-002 (versioned XPC protocol), IPC-003 (peer code-signing validation) and IPC-005 (input size and schema validation), for one read-only method.

Amended on 2026-12-07 by [ADR 0033](0033-dns-domain-policy.md) D6a: the same channel, as `ProviderChannel`, also serves the DNSProxy extension, where the app may send one command; since D6b that is `apply`, which carries the policy document, bounded to 64 KiB. The NetworkFilter service stays read-only. With it, `ProviderDiagnosticsChannel` became `ProviderChannel`, `ReplyGate` became the shared `ExchangeGate` in `Services/ProviderChannel/`, and the tests named below moved to `ProviderChannelTests` and `ExchangeGateTests`.

Amended on 2026-12-10 (NET-025, #37): the packet tunnel has no diagnostics yet. `ProviderChannel` is macOS only, and an iOS or tvOS app extension would need `sendProviderMessage` instead. See [ADR 0040](0040-packet-tunnel-dns-filter.md) Consequences.

## Context

NET-006 needs: "Given a failed provider, when diagnostics are opened, then the state and last error are shown". The app already knows its own errors: the system extension request, the install state and the `NEFilterManager` save and read ([ADR 0025](0025-system-extension-lifecycle.md), [ADR 0026](0026-filter-configuration.md)). The provider's own failures reach only the unified log: a refused policy that denies every flow, a refused replay, a failed `apply(NEFilterSettings)` at start ([ADR 0027](0027-content-filter-provider.md), [ADR 0028](0028-filter-policy-updates.md)).

| Constraint | Source |
|---|---|
| Show the provider state and its last error | #27, [roadmap 1.6](../../roadmap/01-network-security.md#16-ui) |
| The NetworkFilter system extension runs as root; its App Group container is in root's home, out of reach of the sandboxed app | `NetworkExtension` system extension model |
| A sandboxed app reads no other process's log | App Sandbox, ADR 0008 |
| A Mach service of an extension starts with the App Group | [ADR 0005](0005-extension-shells.md) D4 |
| No IPC, no storage and no wait on the decision path | ADR 0027 D1, F1 |
| The policy identifier is issuer-chosen and stays private | [ADR 0024](0024-decision-explanations.md) D3 |
| Error messages do not expose system internals | ADR 0025 D5 |
| Decode with typed `Codable` only, bounded | [ADR 0011](0011-versioned-schemas.md), [AGENTS.md](../../AGENTS.md) |

Trust boundary: TB2 ([THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries)), between the host app and the NetworkFilter system extension.

| Threat | Example |
|---|---|
| D-T1: A foreign process reads the provider state | Local malware (X2) connects to the Mach service and learns which policy revision runs, or that every flow is denied |
| D-T2: A spoofed service reports a healthy provider | A process of another team registers a look-alike name, and the app shows **Running** while the filter is down |
| D-T3: A malformed or oversize reply harms the app | A reply of megabytes, or a document with unknown fields, reaches the decoder |
| D-T4: The record leaks private data or internals | The issuer-chosen policy identifier or an OS error description appears on screen or in a log |
| D-T5: The channel slows flow decisions | `handleNewFlow` waits for the lock that an XPC reply holds |
| D-T6: An unknown answer reads as healthy | A timeout or a stopped extension leaves the last good record on screen |

## Decision

### D1: A typed, versioned record of closed sets (D-T3, D-T4)

`ProviderDiagnostics` (`WardAxisFilter`) is a `SchemaBody` of kind `wardaxis.provider-diagnostics`, version 1. It encodes and decodes through `SchemaCodec` only. Fields:

| Field | Values |
|---|---|
| `state` | `running`, `stopped` |
| `policy` | `baseline`, `vendor`, `none` (while running: every flow is denied) |
| `policyRevision` | Present only for `vendor`, at least 1 |
| `lastError` | `policyNotData`, `policyInvalid`, `policyReplayRefused`, `startFailed`, with the time it occurred |
| `startedAt` | Present only while `running` |

`validate()` refuses every other combination. The record holds no policy identifier, no rule name and no OS error text. Dates are whole seconds.

`ProviderDiagnosticsRecorder` keeps the record behind its own `Mutex`. `FilterLifecycle` updates it on start, update and stop, from the outcome and the store's snapshot after the operation: a refused replay keeps reporting the old revision. A stop keeps the last error. When `apply` fails, `FilterLifecycle.stopAfterFailedStart()` records `startFailed` and stops, under the same lock as every other write. An update while stopped changes nothing. The `record*` methods are internal to `WardAxisFilter`, so only `FilterLifecycle` writes the record.

### D2: One read-only method (D-T1, D-T5)

The `@objc` protocol `NetworkFilterDiagnosticsXPC` has one method, `diagnostics(reply:)`. The app can send no command, so the channel adds no way to change the filter. The extension listens on its existing Mach service, `<team>.<host bundle ID>.networkfilter`. The reply reads the recorder only: its lock is not the decision lock, and `handleNewFlow` does not change. The system checks a Mach service in once per process, and NetworkExtension may create a new provider object for each filter session. So the listener and the recorder live for the process, not for a provider. `main.swift` is the composition root: it creates both once, as locals of one function, before `NEProvider.startSystemExtensionMode()`, keeps them alive with `withExtendedLifetime` and never invalidates the listener. The provider reaches the recorder through `FilterLifecycle(diagnostics:)`. A filter restart in the same process therefore keeps the last error, and the app can read `startFailed` after a failed start.

No type creates or owns a shared instance, so the no-singleton rule holds. One handoff stays process-wide, because NetworkExtension creates the provider with `init()` and takes no dependency: `FilterDataProvider.inject(diagnostics:)` stores the recorder in a private write-once slot, and each provider reads it at init. A second call changes nothing, so nothing can swap the recorder that the listener serves. Without the handoff the provider still filters, with a recorder that nobody serves, and logs a fixed line: a crash would remove the filter.

Rejected: a holder type with static properties (a singleton in all but name), and typed `NotificationCenter` messages (delivered asynchronously, so the record could fall out of order with the lifecycle lock).

### D3: Code-signing requirements in both directions (D-T1, D-T2)

Each side accepts its peer only when the peer's code satisfies `identifier "<id>" and anchor apple generic and (<Mac App Store leaf> or certificate leaf[subject.OU] = "<team>")`, the team form of `SignatureClaims`.

| Side | API | Peer `<id>` | `<team>` |
|---|---|---|---|
| Extension | `NSXPCListener.setConnectionCodeSigningRequirement` | Its own bundle ID minus `.networkfilter` | Its own signature |
| App | `NSXPCConnection.setCodeSigningRequirement`, before `resume()` | `WANetworkFilterBundleIdentifier`, validated ([ADR 0006](0006-debug-system-extension-activation.md) D2) | Its own signature, read at each fetch |

No identifier is written into the build twice. The builder accepts only `[A-Za-z0-9.-]` identifiers and a 10-character team, so no quote or operator enters the requirement. The builder returns a requirement only when `SecRequirementCreateWithString` compiles it, because `setCodeSigningRequirement` raises an Objective-C exception on a malformed string, which would crash the app instead of failing closed. An unsigned or ad hoc process has no team: the extension opens no listener and the app dials no service. The app computes the Mach service name, `<own team>.<host bundle ID>.networkfilter`; the build holds no second copy of it. A peer that fails the requirement (`NSXPCConnectionCodeSigningRequirementFailure`) is reported as `peerRejected`, apart from a stopped extension.

### D4: Bounded on both sides (D-T3)

`ProviderDiagnosticsChannel.maximumReplySize` is 4096 bytes. The extension sends empty data instead of a larger record. `ProviderDiagnosticsChannel.decodeReply(_:)`, shared by both sides' tests, refuses empty or larger data before `SchemaCodec.decode`, which applies its own size and depth bounds. NSXPC itself decodes the `Data` before the app's check, so the bound against a hostile sender rests on D3: only the signed extension can answer.

### D5: Unavailable is never healthy (D-T6)

`ProviderDiagnosticsService` makes one connection per read, with a 2-second timeout, and always invalidates it. The reply, the error handler, the timeout and the cancellation of the calling task race in `ReplyGate`; the first one resolves the read, once, and the continuation is resumed outside the lock. No invalidation handler takes part: NSXPC calls the error handler, with its cause, for a message still waiting when the connection ends, so a failed requirement reads as `peerRejected` and not as `notRunning`. A cancelled read is not logged as a timeout and stores nothing on screen; the screen reads again when it reappears. The endpoint is resolved at each fetch, so building the container does no Security call. Every failure maps to a closed set: `unsupportedPlatform`, `invalidConfiguration`, `notRunning`, `peerRejected`, `timedOut`, `invalidReply`. The Diagnostics screen reads three sources independently: the install state, the filter configuration and the provider record. A source that fails shows **Unavailable** in its own rows and hides neither of the others. **Refresh** reads all three again; nothing is cached across reads. `FilterConfigurationService` runs its calls on the shared `NEFilterManager` one at a time (`SerialCalls`), so the Diagnostics read cannot interleave with a save from the Network Filter tab and return or save an old configuration.

### D6: macOS only, until iOS and tvOS have a provider

The Diagnostics screen sits in the Network Filter tab, which is macOS only ([ADR 0029](0029-approval-status-recovery.md) D4). Off macOS the service fails with `unsupportedPlatform`. NET-024 and NET-025 add their providers to the same record.

## Alternatives considered

- **A status file in the App Group container.** No IPC. Rejected: the extension runs as root, so the file lands in root's container, which the sandboxed app cannot read.
- **Read the unified log from the app.** No change to the extension. Rejected: the sandbox gives `OSLogStore` the app's own process only.
- **Wait for IPC-002 and IPC-003 (phase 3).** One protocol for all components. Rejected: NET-006 needs the data now. This channel follows the same rules (versioned schema, peer requirement, bounded input), so IPC-002 can absorb it.
- **Return `NSError` descriptions.** Rich detail. Rejected (D-T4): it exposes OS internals.

## Consequences

- The record lives in the extension process's memory. It survives a filter restart in the same process, but a new process (a reboot, an update, a crash) starts with no last error. Persisting it needs root-side storage; deferred to IPC-009.
- The Diagnostics screen is the push route `Route.providerDiagnostics`, so the coordinator can pop and address it.
- A `wardaxis.baseline.audit` document at revision 1 issued as a vendor policy reads as the baseline. Reserving the `wardaxis.` identifier prefix belongs to policy validation (TB4), not to this ADR.
- Open: the listener accepts each connection and the system checks the requirement; whether an unsigned local process can hold idle connections open in the root extension is checked on the test VM. The Mac App Store branch of the requirement is checked on the first TestFlight build with `codesign -v -R`.
- The real XPC round trip and both requirements are checked only on a signed build, on the test VM.
- DEBUG builds gain `-WardAxisDemoRefusedFilterPolicy`. It saves a well-formed policy with an unsupported schema version, so the VM can show a refused policy and the Diagnostics screen.
- IPC-002 and IPC-003 start from this channel instead of from nothing.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `ProviderDiagnosticsTests`, `ProviderDiagnosticsRecorderTests`, `FilterLifecycleDiagnosticsTests` (`WardAxisFilter`) | Test | The recorder maps every start, update and stop outcome, and ignores an update while stopped; the record round-trips; the decode refuses a wrong kind or version, an unknown case, a bad revision, a contradictory state; the encoding holds no policy identifier | D1 |
| `ProviderDiagnosticsChannelTests` (`WardAxisFilter`) | Test | The requirement builder refuses quotes, spaces, operators, empty, overlong and malformed teams; the service name and host ID accept only the exact form | D3 |
| `ProviderDiagnosticsReplyTests`, `ProviderDiagnosticsChannelTests` (`WardAxisFilter`) | Test | `decodeReply` refuses empty, oversize and malformed replies; the service name and requirement accept only the exact form and compile | D3, D4 |
| `ProviderDiagnosticsReplyGateTests`, `ProviderDiagnosticsServiceDecodeTests` (`UnitTests`) | Test | A read resolves once under racing finishes, a late reply after the timeout, and cancellation; the error mapping; off macOS a read fails as unsupported | D5, D6 |
| `ProviderDiagnosticsViewModelTests` (`UnitTests`) | Test | A failed provider shows its state and last error; each service error shows Unavailable, never Running; one failed source hides no other; Refresh reads all sources again | D5 |
| Manual check on the test VM (`run-checks.sh`) | Review | With a refused policy saved, Diagnostics shows Running, "every flow is denied" and the last error; the provider keeps answering, with the same process, after filtering is turned off and on; with the extension removed, it shows Unavailable | D2, D3, D5 |
