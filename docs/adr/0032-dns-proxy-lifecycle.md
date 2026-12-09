# ADR 0032: DNS proxy lifecycle and pass-through provider

## Status

Accepted on 2026-12-06 (NET-016, #29).

Amended on 2026-12-06 (#30): the provider decides each query against the policy and answers a blocked one locally; the consent text says so. See [ADR 0033](0033-dns-domain-policy.md).

Amended on 2026-12-06 (#31): the provider keeps allowed answers in a bounded in-memory cache, and the consent text says so. See [ADR 0035](0035-dns-answer-cache.md).

Amended on 2026-12-07 (#33): a policy can name the upstream resolver, which then replaces the one the app addressed in D5, and the consent text says so. See [ADR 0036](0036-upstream-resolver-configuration.md).

Amended on 2026-12-07 (#32): an A or AAAA answer must also fit its question; over TCP one that does not fit gets SERVFAIL. See [ADR 0035](0035-dns-answer-cache.md) D7.

Amended on 2026-12-08 (#35): the DoH and DoT deferral (NET-023) is analyzed in [ENCRYPTED-DNS.md](../ENCRYPTED-DNS.md); the follow-ups are #269 to #272 (NET-030 to NET-033).

## Context

The DNSProxy system extension has been signed, embedded and entitled since PRE-005, but it was a shell. Its `startProxy` failed ([ADR 0005](0005-extension-shells.md) D2), and nothing in the app could activate it. NET-016 adds its lifecycle and removal, and its acceptance criterion is: *given the DNS proxy enabled, when a query is made, then it is proxied*. Domain policy (NET-018), the cache (NET-019), the choice of upstream resolver (NET-021), retry (NET-022) and DoH or DoT (NET-023) are separate tickets.

| Constraint | Source |
|---|---|
| A system extension is activated only after an in-app confirmation, and the identifier comes from the build and is checked | [ADR 0025](0025-system-extension-lifecycle.md) D1, [ADR 0006](0006-debug-system-extension-activation.md) D2 |
| A configuration is saved only for our own provider; a foreign configuration is only removable; removal order is configuration first, then deactivation | [ADR 0026](0026-filter-configuration.md) D2, D4 |
| Every DNS message is parsed with `WardAxisDNS`, and the caller fails closed on each error | [ADR 0031](0031-dns-wire-parsing.md) D4, D5 |
| App Store entitlement values only (`dns-proxy`); App Sandbox on every macOS bundle | [ADR 0004](0004-network-extension-entitlements.md) D2, D4 |
| The DNS proxy ships on macOS only; iOS needs supervision | roadmap §1.4 |
| The consent text says what the provider sees | [PRIVACY.md](../PRIVACY.md) |

Trust boundaries: TB2 (the host app and its embedded components, and `sysextd`) for the lifecycle, and TB10 (network flows and NE providers) for the provider. See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| T1: The wrong extension is activated or configured | A tampered Info.plist names another team's DNS proxy, and the app saves a configuration that routes every lookup to it |
| T2: A foreign configuration is adopted | The app's own `NEDNSProxyManager` slot names another provider (a wrong build setting, an older app version), and the app enables it, so lookups go to a bundle it did not review |
| T3: Removal leaves DNS routed to a stopped provider | The extension is deactivated first; the saved configuration then points at nothing, and lookups fail or bypass the proxy |
| T4: A hostile local query or response exploits the provider | A process sends a crafted DNS message, or a resolver on the path answers with one, to crash the provider or read memory (X1, X2) |
| T5: A spoofed or late answer is accepted | An off-path host answers a pending query with the right port and a guessed ID, or with a different question |
| T6: Unbounded resources | A process opens thousands of flows or pipelines thousands of TCP queries, and the provider's memory grows without limit |
| T7: Lookups leak into logs | A name or address is logged and ends up in a sysdiagnose |
| T8: A flow ends in no defined state | An unknown flow type or an error path leaves the flow neither served nor closed, so its slot and socket stay in use and nothing counts the refusal |

## Decision

### D1: One system extension seam with a component (T1)

`SystemExtensionComponent` (`networkFilter`, `dnsProxy`) names each component and its Info.plist key: `WANetworkFilterBundleIdentifier` or `WADNSProxyBundleIdentifier`. The build fills each key from `NETWORK_FILTER_BUNDLE_ID` or `DNS_PROXY_BUNDLE_ID`. `SystemExtensionIdentifier.resolve(in:component:)` and `SystemExtensionService(bundle:component:)` take the component. The ADR 0006 D2 check `resolve(rawValue:hostBundleID:)` is unchanged, so a missing or malformed DNS key fails with `invalidIdentifier` and no request is built. `AppContainer` has two system extension slots, `systemExtensionService` and `dnsProxyExtensionService`.

### D2: DNS proxy configuration service (T1, T2)

`DNSProxyConfigurationService` mirrors `FilterConfigurationService`, using `NEDNSProxyManager`.

- The state is `notConfigured`, `saved` or `foreign`. `NEDNSProxyManager.shared()` reads only the app's own configuration slot. A configuration in that slot is `.foreign` when its `NEDNSProxyProviderProtocol.providerBundleIdentifier` is not our resolved identifier. A foreign configuration is never edited or enabled; it can only be removed, by its own button or by **Turn Off DNS Protection** (D4).
- The app saves one shape only: our provider and the app's display name.
- `NEDNSProxyManagerError` maps to `DNSProxyConfigurationError`, which has a fixed `logName` per case for public logs.
- macOS preferences are the only store. The tab reloads on appear, after each write, and on `NEDNSProxyConfigurationDidChange`. `SerialCalls` and `OwnChangeWindow` move to `ConfigurationCallSupport.swift`, and both configuration services share them.
- Off macOS every call fails with `unsupportedPlatform`.

### D3: A separate DNS Protection tab with its own consent (T1)

The DNS proxy gets its own macOS-only tab (`AppCoordinator.Tab.dnsProxy`), not a section of the Network Filter tab. Each provider has its own consent and can be removed on its own (roadmap §1.4, "every provider can be disabled and removed").

- Activation needs an in-app confirmation. Its text says what the provider sees and does today: it passes each lookup to the DNS server the app chose, stores none, and blocks nothing yet.
- The routing switch is allowed only when the extension reports enabled and the configuration has been read (ADR 0026 D3).
- The routing switch has no second in-app confirmation, unlike the filter switch of ADR 0026 D1. The consent was given at activation, macOS shows its own allow prompt on the first save, and the switch makes the provider see lookups only, never block them.
- The component-neutral part of the lifecycle (request runner, generation counter, approval state, recovery remedies, install-state polling) moves from `NetworkFilterViewModel` into `SystemExtensionLifecycleModel`. Both tabs use it, so both components follow the same ADR 0025 and ADR 0029 rules.

### D4: Removal removes the configuration first (T3)

**Turn Off DNS Protection** removes the configuration in the app's slot, our own or a foreign one, then deactivates the extension. A foreign one is removed too, so that no lookup stays routed to a provider the app did not review. A failed configuration removal still deactivates, and the failure shows a remedy. Removal needs no confirmation and stays available when the install state is unknown (ADR 0025 D4).

### D5: The provider is a fail-closed pass-through (T4, T5, T6, T7, T8)

`startProxy` succeeds. Each query goes to the resolver the app addressed, or to the one the policy names ([ADR 0036](0036-upstream-resolver-configuration.md)), over a new `NWConnection`. `flow.setMetadata(on:)` keeps the traffic attributed to the app.

| Rule | Value |
|---|---|
| A query goes to remote port 53, is at most 4,096 bytes, parses with `DNSMessage(wire:)`, has `QR = 0` and exactly one question (`DNSQueryAdmission`, `DNSExchangeCheck.query`) | Otherwise the query is dropped and counted. A TCP flow to another port is closed before any upstream connection |
| A response must parse, have `QR = 1`, the same ID and a byte-identical question (`DNSExchangeCheck.response`); an A or AAAA answer must also fit its question ([ADR 0035](0035-dns-answer-cache.md) D7) | Otherwise it is dropped and the wait continues; a TCP answer that matches but does not fit gets SERVFAIL |
| Rejected answers per UDP exchange or TCP flow | 8, then the exchange or flow is abandoned |
| UDP: one upstream connection per try, with a fresh source port ([ADR 0037](0037-dns-timeout-retry.md)). A connection is never cancelled before it starts, and every wait ends at its deadline (`withDeadline`) | — |
| TCP: two-byte length framing in both directions (`DNSStreamFramer`); zero length or a framing error closes the flow; buffer at most 2 + 65,535 bytes | — |
| Concurrent flows, across all processes | 512; over the cap the flow is refused |
| UDP datagrams or open TCP queries per flow | 32; over the cap a UDP datagram is dropped, a TCP flow is closed |
| Exchanges in flight across all flows (`DNSExchangeBudget`) | 1,024; over the budget the query is dropped |
| Query-to-answer timeout | 5 s |
| Idle timeout, UDP and TCP | 30 s with nothing in flight. TCP counts only complete, admitted frames as activity, so trickled bytes or junk frames cannot hold a flow open |
| Any other flow type | Accepted, then closed with `NEAppProxyFlowError.refused` |
| `handleNewFlow` | Always returns `true`, and every path ends with the flow served or closed and counted. Returning `false` makes the system discard the flow, but leaves no record of why (T8) |
| Logs | Only the fixed `logName` of a drop reason, once per reason, and counters at stop. Never a name, an address or message bytes (T7) |

The pure rules live in `WardAxisDNS` (`DNSProxyLimits`, `DNSQueryAdmission`, `DNSExchangeBudget`, `DNSFlowRegistry`, `DNSFlowTracker`, `DNSOpenQueryTable`, `withDeadline`), so `swift test` covers them without NetworkExtension. The relays in `Extensions/DNSProxy` only move bytes between the flow and `NWConnection`.

The worst case a local process can hold is 1,024 queries of 4,096 bytes for 5 s each, plus 512 TCP framers of at most 2 + 65,535 bytes.

The byte-exact question match refuses an answer that changes the case of the name, so DNS 0x20 randomization keeps working. One query gets one answer: a zone transfer (AXFR, IXFR), which answers with several messages, fails over TCP after the first, and no app lookup needs one. A resolver that answers FORMERR without a question gets no answer through the proxy: the next try goes on, and when the tries end the client gets SERVFAIL ([ADR 0037](0037-dns-timeout-retry.md) D3) instead of trusting a message that cannot be matched.

The sandbox blocks outbound sockets, so DNSProxy gets `com.apple.security.network.client` and nothing more ([ADR 0004](0004-network-extension-entitlements.md) D4, amended).

### D6: What this ADR defers

| Item | Owner |
|---|---|
| Domain policy and the `labels` → `FlowHost` converter | NET-018, done in [ADR 0033](0033-dns-domain-policy.md) |
| TTL cache | NET-019, done in [ADR 0035](0035-dns-answer-cache.md) |
| A chosen upstream resolver instead of the one the app addressed | NET-021, [ADR 0036](0036-upstream-resolver-configuration.md) |
| Retry and per-resolver timeout | NET-022, [ADR 0037](0037-dns-timeout-retry.md) |
| DoH and DoT | NET-023 |
| Per-process caps | Open; today one process can fill the shared caps (see THREAT-MODEL known gaps) |
| A remedy for a declined macOS allow prompt on save | Open: `NEDNSProxyManagerError` has no permission-denied case, so the tab shows the generic failure with its code. The VM run records the code macOS returns |

## Alternatives considered

- **A DNS section in the Network Filter tab.** Fewer files. But one view model would own two extensions and two configurations, and the consent for DNS would mix with the consent for flow filtering. Rejected (consent clarity, T1).
- **Lifecycle only, with a provider that declines every flow.** It is smaller, but the system discards a declined flow, so every lookup fails while the switch is on, and the acceptance criterion fails. Rejected.
- **One shared upstream UDP socket for all queries.** Fewer sockets. But matching then rests on the 16-bit ID alone across all processes, and one spoofed answer can reach the wrong client. Rejected (T5).
- **Forward unparsed bytes.** Lower latency. But ADR 0031 requires every message to pass the parser, and NET-018 needs parsed names. Rejected (T4).
- **Separate `NEDNSProxyManager` code inside `FilterConfigurationService`.** The two managers have different types, errors and notifications; one service per manager keeps each mapping closed. Rejected.

## Consequences

- DNSProxy links `WardAxisDNS` and `WardAxisTelemetry`. `docs/PROJECT-STRUCTURE.md` lists it.
- The VM check (`scripts/vm/run-checks.sh`) gets a DNS step: activate, approve, turn on, a lookup succeeds while the provider runs, turn off removes both.
- Without a configured resolver, the proxy trusts the resolver each app chose. A policy can name the upstream instead ([ADR 0036](0036-upstream-resolver-configuration.md)). Domain policy is in [ADR 0033](0033-dns-domain-policy.md).
- `PRIVACY.md` and the consent text described a pass-through. NET-018 updated both when blocking started.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `SystemExtensionIdentifierTests`, `SystemExtensionServiceTests` | Test | DNS key resolves to `<app>.dnsproxy`; a missing or malformed key refuses every request | D1 |
| `DNSProxyConfigurationServiceTests` | Test | Shape, foreign classification, invalid identifier, error mapping | D2 |
| `DNSProxyViewModelTests`, `SystemExtensionLifecycleModelTests` | Test | Confirmation before activation, toggle gating, removal order, failed removal still deactivates, foreign is only removable, late answers ignored | D3, D4 |
| `NetworkFilterViewModelTests`, `ProviderDiagnosticsViewModelTests` | Test | The lifecycle extraction changes no Network Filter behavior | D3 |
| `AppContainerTests` | Test | The new slots are mocks under test | D1, D2 |
| `WardAxisDNS` tests for `DNSStreamFramer`, `DNSExchangeCheck`, `DNSQueryAdmission`, the flow bookkeeping, `DNSOpenQueryTable` and `withDeadline` | Test | Zero, oversize and split prefixes, concatenated frames, poisoned stream, QR flag, ID and question mismatch, zero or two questions, malformed bytes; port other than 53 and oversize queries; flow cap and refusal after stop, close once, per-flow and global caps; timeout, idle, client-finished and rejection-limit verdicts; a deadline that returns when the body never completes | D5 |
| `EntitlementsTests`, `EmbeddedBundlesTests`, `scripts/verify-entitlements.py` | Test, script | NE values and the reviewed embedded set are unchanged; only the app and DNSProxy have `network.client`, no bundle has `network.server` | D1, D5 |
| `scripts/vm/run-checks.sh` DNS step on the test VM | Manual | A lookup is proxied while the provider runs; turning off removes the configuration and the extension | D4, D5 |
