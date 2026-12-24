# WardAxis components: behavior alone and together

This document describes how the app, the extensions and the channels between them work: each component alone, then all of them together. Code state: branch `feat/30-dns-policy-evaluation` (NET-018, #30). The ADRs record the decisions and their rationale; this document collects them per component. When this document and an ADR disagree, the ADR is correct. The Ukrainian version is [COMPONENTS.uk.md](COMPONENTS.uk.md).

Terms:

| Term | Meaning |
|---|---|
| App | `WardAxis.app`, one multiplatform SwiftUI target (macOS, iOS/iPadOS, tvOS) |
| System extension | A separate macOS process that `sysextd` installs after the user approves it. It runs as root, outside the app process |
| Provider | The NetworkExtension class in an extension: `FilterDataProvider`, `DNSProxyProvider` and so on |
| Configuration | A NetworkExtension record in the system preferences (`NEFilterManager`, `NEDNSProxyManager`). The app saves it; the system starts the provider from it |
| Policy | A `SecurityPolicy` document (`WardAxisPolicy`), encoded by `SchemaCodec` |
| Snapshot | A compiled, validated policy in the provider's memory (`PolicySnapshotStore`, [ADR 0022](adr/0022-policy-snapshots.md)) |
| Baseline | An audit policy of revision 1: it allows everything and records nothing. It applies when no policy is saved |

---

## 1. Overview

| Component | Type | Platforms | Process | State today |
|---|---|---|---|---|
| WardAxis (app) | App | macOS, iOS, tvOS | User, App Sandbox | Works. On macOS it manages two extensions |
| NetworkFilter | System extension, `filter-data` | macOS | Root, App Sandbox | Works: decides every new socket flow ([ADR 0027](adr/0027-content-filter-provider.md)) |
| DNSProxy | System extension, `dns-proxy` | macOS | Root, App Sandbox | Works: checks every DNS query against the policy and sends it to the resolver the policy configures ([ADR 0032](adr/0032-dns-proxy-lifecycle.md), [ADR 0033](adr/0033-dns-domain-policy.md), [ADR 0036](adr/0036-upstream-resolver-configuration.md)) |
| TransparentProxy | System extension, `app-proxy` | macOS | Root | Shell: refuses to start |
| URLFilter | ExtensionKit | macOS, iOS | System | Works: returns a Bloom prefilter compiled from the policy; the system asks the PIR server about each possible match ([ADR 0038](adr/0038-url-filter.md)) |
| PacketTunnel | App extension | iOS, tvOS | System | DNS-only packet tunnel: decides each query against the policy ([ADR 0040](adr/0040-packet-tunnel-dns-filter.md)) |
| SafariWebExtension | App extension | macOS, iOS | Safari | Works: gives Safari block rules compiled from the policy, and checks for a change every minute ([ADR 0042](adr/0042-safari-blocking-rules.md), [ADR 0043](adr/0043-safari-rule-updates.md)) |
| MailExtension | App extension (MailKit) | macOS | Mail | Shell: declares no capability |
| Agent | Login item | macOS | User | Shell: exits at once. Nothing registers it |

Packages that the extensions share with the app:

| Package | Used by | Provides |
|---|---|---|
| `WardAxisCore` | All | Schemas, `SchemaCodec`, `BoundedJSON`, field rules |
| `WardAxisPolicy` | App, NetworkFilter, DNSProxy, URLFilter, PacketTunnel, SafariWebExtension | Policy model, matching, snapshots, `ProviderPolicyDocument`, `ProviderPolicyLoader` |
| `WardAxisFilter` | App, NetworkFilter, DNSProxy | `FilterLifecycle`, `AuditTokenIdentityResolver`, the XPC diagnostics channel |
| `WardAxisDNS` | DNSProxy, PacketTunnel | DNS parsing, limits, TCP framing, exchange check, NXDOMAIN answer |
| `WardAxisDNSPolicy` | DNSProxy | `DNSQueryDecider`, `DNSPolicyLifecycle` |
| `WardAxisTelemetry` | All | `Log` over `os.Logger` |

---

## 2. Each component alone

### 2.1 App

#### Launch

1. `Application.init` configures the log and creates `AppContainer.production()` once.
2. The container creates every long-lived service. Views get them through `@Environment(\.appContainer)`.
3. `RootView` shows the splash screen, then the tabs.
4. `Application` forwards the scene phase to `ConfigurationService`: in the background the server connection closes; in the foreground it reconnects.

#### What the app does on each platform

| Function | macOS | iOS / iPadOS | tvOS |
|---|---|---|---|
| Home, Decisions, Settings tabs, logs | Yes | Yes | Yes (the log viewer is a placeholder) |
| Network Filter tab | Yes | No: the route is refused | No |
| DNS Protection tab | Yes | No | No |
| Provider diagnostics (XPC) | Yes | No (`unsupportedPlatform`) | No |
| Configuration feed from the server | Code exists, no connection: `NoClientIdentityProvider` | Same | Same |

On iOS and tvOS the extension services always return `unsupportedPlatform`. The app installs and configures no extension there.

#### Extension services (macOS)

| `AppContainer` slot | What it does | System API |
|---|---|---|
| `systemExtensionService` | Activates, replaces and deactivates NetworkFilter. Reads the install state | `OSSystemExtensionManager` |
| `dnsProxyExtensionService` | The same for DNSProxy | `OSSystemExtensionManager` |
| `filterConfigurationService` | Saves, enables, disables and removes the filter configuration. Puts the policy into `vendorConfiguration` | `NEFilterManager` |
| `dnsProxyConfigurationService` | The same for the DNS proxy. Puts the policy into `providerConfiguration` | `NEDNSProxyManager` |
| `providerDiagnostics` | Reads the NetworkFilter state over XPC | `NSXPCConnection` |
| `decisionEvents` | Decision events for the Decisions tab. No source in Release; the demo source in DEBUG | — |

Rules that both tabs share:

- **In-app consent before activation.** The extension runs as root, so the request goes to the OS only after the user confirms the dialog (`confirmEnable()`). The user then allows the extension in System Settings ([ADR 0025](adr/0025-system-extension-lifecycle.md) D1, [ADR 0032](adr/0032-dns-proxy-lifecycle.md) D3).
- **State polling.** While the tab is on screen, the model reads the install state once a second (`propertiesRequest`). A failed query never reads as "allowed" ([ADR 0029](adr/0029-approval-status-recovery.md)).
- **Replacement after an update.** The request delegate always answers `.replace`, so a new app version replaces the installed extension ([ADR 0025](adr/0025-system-extension-lifecycle.md) D4).
- **A configuration is saved only for a running extension**, and only after it was read ([ADR 0026](adr/0026-filter-configuration.md) D3).
- **Foreign configuration.** The app never adopts a configuration whose provider is not its exact bundle ID. The user can only remove it ([ADR 0026](adr/0026-filter-configuration.md) D2).
- **Removal in the safe order.** The configuration goes first, then the extension. A failure of the first step does not stop the second ([ADR 0026](adr/0026-filter-configuration.md) D4, [ADR 0032](adr/0032-dns-proxy-lifecycle.md) D4).
- **One call at a time.** `SerialCalls` orders the calls to the shared manager, so a read cannot interleave with a save.
- **Own changes do not wake the app.** A save posts `...ConfigurationDidChange`. `OwnChangeWindow` ignores notifications during the app's own call and for 1 s after it.
- **The policy updates when the tab opens.** If the configuration is enabled and the document changed, `savePolicy()` saves it again. Otherwise it writes nothing ([ADR 0028](adr/0028-filter-policy-updates.md) D4).
- **Errors.** The UI shows a step for the user, never an internal error name.

#### Where the policy comes from

| Build | Policy document |
|---|---|
| Release | None. Both providers run on the audit baseline |
| DEBUG with `-WardAxisDemoFilterPolicy` | `DemoFilterPolicy`, revision 3: drops the flows of `/usr/bin/curl` and answers `blocked.wardaxis.test` with NXDOMAIN |
| DEBUG with `-WardAxisDemoFilterPolicy -WardAxisDemoUpstreamResolver` | The same policy at revision 4 with `dnsResolvers` `1.1.1.1:53`: the DNS proxy sends every query there ([ADR 0036](adr/0036-upstream-resolver-configuration.md)) |
| DEBUG with `-WardAxisDemoFilterPolicy -WardAxisDemoFailoverResolver` | Revision 5 with `dnsResolvers` `192.0.2.1:53` (unreachable) then `1.1.1.1:53`: each query fails over to Cloudflare after 2 s ([ADR 0037](adr/0037-dns-timeout-retry.md)) |
| DEBUG with `-WardAxisDemoFilterPolicy -WardAxisDemoUnreachableResolver` | Revision 6 with `dnsResolvers` `192.0.2.1:53` only: each query gets SERVFAIL within 5 s ([ADR 0037](adr/0037-dns-timeout-retry.md)) |
| DEBUG with `-WardAxisDemoRefusedFilterPolicy` | A document of schema version 999. The providers refuse it: the filter drops every flow, the DNS proxy blocks every query |

The same document goes into both configurations. The server configuration feed does not deliver a policy to the providers yet.

### 2.2 NetworkFilter (content filter)

#### Process

`main.swift` is the composition root ([ADR 0030](adr/0030-provider-diagnostics.md) D2):

1. It turns on the `filter` log category.
2. It creates one `ProviderDiagnosticsRecorder` for the process.
3. It opens the XPC diagnostics listener on the Mach service `<team>.com.agnidia.wardaxis.networkfilter`. If the name, the bundle ID or the signing team do not agree, there is no listener, and the app reads the provider as unavailable.
4. It hands the recorder to the provider through the write-once slot `FilterDataProvider.inject(diagnostics:)`.
5. It calls `NEProvider.startSystemExtensionMode()` and `dispatchMain()`.

The listener and the recorder live as long as the process. The system can create several provider objects in one process; each object has its own `FilterLifecycle`, but they share the recorder. So the last error survives a filter restart in the same process.

#### Provider lifecycle

| Event | Behavior |
|---|---|
| `startFilter` | Subscribes to `filterConfiguration` changes (KVO) first, then reads the policy from `vendorConfiguration["policy"]` and publishes it into a new, empty store. Then `apply(NEFilterSettings(rules: [], defaultAction: .filterData))`: every flow goes to `handleNewFlow`. Starts the audit timer only after that succeeds |
| `apply` fails | Stops the lifecycle and passes the error to the system. The recorder keeps `startFailed` |
| Configuration change | `FilterLifecycle.update`: a newer revision is published, an older or equal one is refused as a replay, a removed document resets to the baseline, a refused document removes the snapshot and every flow is dropped ([ADR 0028](adr/0028-filter-policy-updates.md) D2) |
| `handleNewFlow` | Reads the flow into a `FilterFlowObservation`, makes one `decide` call, returns `.allow()` or `.drop()`. No IPC, no storage read, no log line. No snapshot gives `.drop()` |
| `stopFilter` | Removes the observation, stops the timer, drains the audit buffer one last time |

#### Policy state at start

| Saved | Result |
|---|---|
| Nothing | Baseline: everything allowed, nothing recorded |
| A document that decodes and compiles | Published |
| Not `Data`, oversize, malformed, unknown schema, invalid | Nothing is published. The empty store drops every flow |

Why the two cases differ: a missing policy means "not configured yet", and the filter must not cut the Mac off the network. A refused policy means the issuer meant to deny something, and a silent allow-all would switch the deny rules off ([ADR 0027](adr/0027-content-filter-provider.md) D2).

#### Flow fields

| Field | Source |
|---|---|
| Application | `sourceAppAuditToken` → `AuditTokenIdentityResolver`: a signature check; the Team ID and the platform flag are confirmed by an Apple-anchored requirement. A cache of 256 processes keyed by the whole token (PID and PID version). A process that loses `CS_VALID` becomes unknown for good |
| Host | `remoteHostname`, or the name of the endpoint |
| Address | The IPv4/IPv6 endpoint. A name with no address is `unknown`, so a network deny still applies |
| Transport | TCP, UDP; ICMP has no port; anything else is `unknown` |
| Port | The service port: the remote port on an outbound flow, the local port on an inbound one |

An unknown field applies a `deny` rule and never an `allow` rule ([ADR 0016](adr/0016-application-identity-matching.md)–[ADR 0020](adr/0020-transport-port-matching.md)).

#### Log

- Start and update lines: the load outcome. The policy identifier is `.private`; a refusal reason is `.public`.
- Audit verdicts: a timer drains `AuditVerdictBuffer` every 10 s; each verdict is `.private`, the dropped count is `.public`.
- No line holds a flow's host, address or port.

### 2.3 DNSProxy (DNS proxy)

#### Process

`main.swift` turns on the `dns` log category, builds one `DNSPolicyInbox` and one `DNSPolicyStore` (`policy.json` in the extension's own Application Support, mode 0600), opens the XPC listener on the Mach service `<team>.com.agnidia.wardaxis.dnsproxy`, and hands the inbox and store to the provider once through a write-once slot. Then it calls `startSystemExtensionMode()` and `dispatchMain()`. Each `DNSProxyProvider` object still creates its own `DNSPolicyLifecycle`, identity cache and session, so no policy state survives a stop except the stored file ([ADR 0033](adr/0033-dns-domain-policy.md) D6b, D7).

The extension has the `network.client` entitlement: it opens the connections to the resolver itself. NetworkFilter does not have that entitlement.

#### Start and policy delivery (`DNSProxySession`)

The extension cannot read the app's `providerConfiguration`: its own `NEDNSProxyManager` read returns no document. So the app sends the document over XPC, and the provider keeps the last decided one ([ADR 0033](adr/0033-dns-domain-policy.md) D6b).

```mermaid
sequenceDiagram
    participant App as WardAxis (DNSProxyConfigurationService)
    participant X as XPC listener (ProviderChannel)
    participant I as DNSPolicyInbox
    participant S as DNSProxySession
    participant L as DNSPolicyLifecycle
    participant F as DNSPolicyStore (policy.json)
    Note over S,F: startProxy
    S->>F: load()
    alt valid document
        S->>L: start(document)
    else no file
        S->>L: start(absent): audit baseline
    else unreadable, oversize or refused
        S->>L: startDenyingAll()
    end
    S->>S: flows.open(), register with the inbox
    App->>X: apply(document) after a save or an enable
    X->>X: refuse over 64 KiB (tooLarge)
    X->>I: one call at a time, at most 8 in line
    I->>S: apply
    S->>L: update(document)
    S->>F: save (applied or refused) or remove (no policy)
    S-->>App: fixed outcome code
```

| Situation | Result |
|---|---|
| No stored file | Baseline: every query is forwarded and recorded |
| A document that decodes and compiles | Published and stored. An older or equal revision is a refused replay; the policy in force stays |
| A refused document | No snapshot: every query gets NXDOMAIN. Stored, so a restart blocks too |
| An unreadable, oversize or refused stored file at start | No snapshot: every query gets NXDOMAIN |
| Empty document | The audit baseline; the file is removed |
| `apply` before the start finished or after a stop | `notRunning`; the app tries 6 times over about 30 s |
| A write that fails | The policy stays in force; the answer is `notPersisted` |
| `stopProxy` | The session leaves the inbox and waits for a running apply, so nothing is applied or stored after it |

#### Flow handling

`handleNewFlow` always returns `true`. Returning `false` would hand the flow back to the system unchecked.

| Flow | Action |
|---|---|
| UDP | `DNSUDPFlowRelay`, if the flow cap has room |
| TCP | `DNSTCPFlowRelay`, if the flow cap has room |
| Another type, or over the cap | Accepted and closed at once with `refused` |

The path of one query:

```mermaid
flowchart TD
    Q[Datagram or TCP frame] --> A{Port 53 and at most 4096 bytes?}
    A -- no --> D1[Drop, count]
    A -- yes --> B{Room in the per-flow and global caps?}
    B -- no --> D1
    B -- yes --> C{DNSExchangeCheck.query: parse, QR=0, opcode 0, class IN, one question}
    C -- no --> D1
    C -- yes --> E{DNSPolicyGate.decide: name from labels + application from audit token}
    E -- provider not running --> D1
    E -- block --> N[NXDOMAIN answer + EDE 15; the query never leaves the Mac]
    E -- forward --> F[New connection to the resolver the query was addressed to]
    F --> G{Answer: QR=1, same ID, byte-identical question, within 5 s}
    G -- yes --> W[Write the answer to the client]
    G -- no, up to 8 times --> F
    G -- timeout --> T[Count timeouts, no answer]
```

Details:

- **The name** comes from the raw labels of the query ([ADR 0033](adr/0033-dns-domain-policy.md) D1). A dot inside a label, a byte outside `A–Z a–z 0–9 - _`, an empty label, a label over 63 bytes, or the root name is an unknown host: a deny applies, an allow does not. Labels with `_` match wildcard rules only.
- **What the decision uses:** the host and the application only. Address, transport and port are `.known(nil)` for a query: a port or network rule never blocks a lookup; the filter decides it at connection time ([ADR 0033](adr/0033-dns-domain-policy.md) D3).
- **The application** comes from the flow's `sourceAppAuditToken`, through the same resolver as the filter. Without a token the application is unknown: a deny rule on an application applies.
- **Audit mode** forwards the query and records the verdict in the buffer. A timer drains it every 10 s.
- **The blocked answer** ([ADR 0033](adr/0033-dns-domain-policy.md) D4): RCODE 3, the same question, RA=1, AA=0, RD and CD copied, no SOA, so nothing caches the negative answer for long. If the query had an OPT record, the answer has OPT with UDP size 1232, DO copied, and the EDE option 15 "Blocked".
- **UDP:** each datagram gets its own upstream socket, so the system picks a new source port for each query. A failed datagram does not close the flow. A flow with no activity for 30 s closes.
- **TCP:** `DNSStreamFramer` bounds each direction's buffer. A framing error closes the flow, because the message boundary is lost. NXDOMAIN and resolver answers are written through one `DNSSerialGate`, so two frames cannot interleave. A blocked query takes no place in the open-query table.
- **Metadata:** the upstream connection gets the flow's metadata (`setMetadata`), so the system attributes that traffic to the app that asked.

#### Limits

| Limit | Value |
|---|---|
| Concurrent flows | 512 |
| Queries in flight per flow | 32 |
| Queries in flight across flows | 1024 |
| Query size | 4096 bytes |
| Resolver port | 53 |
| Answer wait | 2 s per try, at most 3 tries along the policy's resolver list, 5 s in all ([ADR 0037](adr/0037-dns-timeout-retry.md)) |
| Flow idle time | 30 s |
| Rejected answers per query | 8 |
| DNS message | 65,535 bytes, at most 1024 records, name at most 255 bytes |

#### Log and counters

- Each drop reason is written once per run, by its fixed name. After that, only the counter grows.
- A block: one `DNS query blocked` line per run and the `blocked` counter. No name, no address, no rule ([ADR 0033](adr/0033-dns-domain-policy.md) D8).
- At stop, one line with every counter: `flowsAccepted`, `flowsRefused`, `flowsClosedOverCap`, `answered`, `blocked`, `queriesDropped`, `responsesDropped`, `upstreamFailures`, `timeouts`, `applies` (apply calls over XPC, answered or refused).
- An `applies` count that rises with no save in the app means a delivery loop. `scripts/vm/check-logs.sh` fails on `applies` above 20.

### 2.4 XPC diagnostics channel (app ↔ NetworkFilter)

One channel, one method, read-only ([ADR 0030](adr/0030-provider-diagnostics.md)).

| Property | Value |
|---|---|
| Mach service | `<team>.com.agnidia.wardaxis.networkfilter`. It starts with the App Group, so only group members may look it up ([ADR 0005](adr/0005-extension-shells.md) D4) |
| Protocol | `NetworkFilterDiagnosticsXPC`, one method `diagnostics(reply:)`. No commands: the channel cannot change the filter |
| Check on the extension side | `NSXPCListener.setConnectionCodeSigningRequirement`: `identifier "com.agnidia.wardaxis"` and a signature of the same team (an Apple leaf with the team's OU, or the Mac App Store leaf) |
| Check on the app side | `NSXPCConnection.setCodeSigningRequirement` before `resume()`: the extension's identifier and the same team |
| Source of the values | Each side's own bundle ID and signing team. No name is written into the build twice. An unsigned or ad hoc process has no team: no listener opens, the app dials nothing |
| Reply | `ProviderDiagnostics` through `SchemaCodec`, at most 4096 bytes. The extension checks the size before it sends, the app before it decodes |
| Reply content | State (`running`, `stopped`), policy kind (`baseline`, `vendor` with revision, `none`), last error (`policyNotData`, `policyInvalid`, `policyReplayRefused`, `startFailed`) with its time, start time. No policy identifier and no OS error text |
| Connection | A new one per read, always invalidated. Timeout 2 s |
| Errors in the app | `unsupportedPlatform`, `invalidConfiguration`, `notRunning`, `peerRejected` (the signing requirement failed), `timedOut`, `invalidReply` |

`ExchangeGate` resolves the race between the reply, the error handler, the timeout and cancellation: the first one ends the read, the rest are ignored. No invalidation handler takes part, so `peerRejected` is never hidden as `notRunning`.

The recorder has its own lock, not the decision lock. A diagnostics read never delays a flow.

The Network Filter → Diagnostics screen reads three sources concurrently: the install state, the filter configuration and the provider record. A failed source shows **Unavailable** in its own rows only. Nothing is cached between reads.

### 2.5 SafariWebExtension (Safari block rules)

Manifest V3 with `declarativeNetRequest`, `nativeMessaging` and `alarms`, no host permission and no content script. The handler answers one exact request with block rules, takes one exact install report, and cancels every other message ([ADR 0042](adr/0042-safari-blocking-rules.md), [ADR 0044](adr/0044-safari-rule-status.md)).

The background script asks for the rules at each start, every minute, and on macOS when the app pushes a check. The push carries no data. The handler keeps the highest accepted policy in its own container and refuses an older one. An empty `withdrawn` file next to a missing policy clears the rules ([ADR 0043](adr/0043-safari-rule-updates.md)).

The handler writes its status to the App Group: the served revision, the rule count, an issue such as an overflow, and whether Safari installed the rules. The URL Filter tab shows it and decides nothing with it ([ADR 0044](adr/0044-safari-rule-status.md)).

### 2.6 Shells

Every shell refuses to work: without a policy, a provider would decide on no basis ([ADR 0005](adr/0005-extension-shells.md) D2).

| Shell | Behavior |
|---|---|
| TransparentProxy | `startProxy` completes with `featureUnsupported`. The system routes no flow to it. The app does not activate it |
| MailExtension | Declares no `MEExtensionCapabilities`, returns no handler |
| Agent | `exit(EXIT_SUCCESS)` at once. `SMAppService` does not register it |

The set of embedded bundles is fixed: `EmbeddedBundlesTests` and `scripts/verify-entitlements.py` refuse any extra or missing bundle ([ADR 0005](adr/0005-extension-shells.md) D3).

The Linux and Windows agents in `Agents/` are placeholders of the same kind, outside the app bundle: each links the shared packages and exits with a non-zero status, so no service manager reports a protected host ([ADR 0034](adr/0034-cross-platform-readiness.md) D3).

---

## 3. All together

### 3.1 Processes and channels (macOS)

```mermaid
flowchart LR
    subgraph User[User session]
        APP[WardAxis.app<br/>sandbox]
        PROC[Other apps]
    end
    subgraph System[macOS]
        SYSX[sysextd<br/>extension install]
        PREFS[(NetworkExtension preferences<br/>NEFilterManager, NEDNSProxyManager)]
        NE[NetworkExtension<br/>flow and DNS routing]
    end
    subgraph Root[System extensions, root]
        NF[NetworkFilter<br/>FilterDataProvider]
        DNS[DNSProxy<br/>DNSProxyProvider]
    end
    RES[(DNS resolver)]
    APP -- activate / deactivate / properties --> SYSX
    SYSX -- installs, starts --> NF
    SYSX -- installs, starts --> DNS
    APP -- save / load / remove + policy --> PREFS
    PREFS -- vendorConfiguration, KVO --> NF
    PREFS -- loadFromPreferences, DidChange --> DNS
    APP -- XPC: diagnostics(reply:) --> NF
    PROC -- socket flows --> NE
    NE -- handleNewFlow --> NF
    PROC -- DNS queries --> NE
    NE -- handleNewFlow --> DNS
    DNS -- allowed queries, port 53 --> RES
```

| Channel | From → to | Mechanism | What passes | Protection |
|---|---|---|---|---|
| Activation | App → `sysextd` | `OSSystemExtensionRequest` | Extension identifier | Validated bundle ID, in-app consent, System Settings approval, password |
| Install state | App → `sysextd` | `propertiesRequest`, once a second | `isEnabled`, `isAwaitingUserApproval`, `isUninstalling` | An unknown answer never means "allowed" |
| Filter configuration | App → NetworkFilter | `NEFilterManager` + KVO on `filterConfiguration` | Provider bundle ID, sockets, `vendorConfiguration["policy"]` | Own provider only; the document passes `SchemaCodec` and snapshot validation |
| DNS configuration | App → DNSProxy | `NEDNSProxyManager` + `NEDNSProxyConfigurationDidChange` | Provider bundle ID, `providerConfiguration["policy"]` | The same; the read is bounded to 5 s; unreadable blocks everything |
| Diagnostics | App → NetworkFilter | NSXPC, Mach service with the App Group prefix | A request with no parameters; a reply of at most 4096 bytes | Signing requirement on both sides |
| Flows | OS → NetworkFilter | `handleNewFlow` | Socket metadata, audit token | Synchronous decision, no IPC |
| DNS | OS → DNSProxy | `NEAppProxyUDPFlow`, `NEAppProxyTCPFlow` | Raw DNS messages, audit token | Bounded parsing, caps, exchange check |

What does not exist:

- The extensions do not talk to each other. NetworkFilter and DNSProxy exchange no data and do not know about each other.
- The extensions do not write to the app. Audit verdicts go to the unified log only. The Decisions tab shows demo events in DEBUG and nothing in Release.
- The extensions do not connect to the management server. Only the app can reach the server, and today it does not connect (no device identity).
- DNSProxy has no XPC diagnostics channel.
- Only the URL filter and the Safari extension read the policy from the shared App Group container ([ADR 0038](adr/0038-url-filter.md) D3, [ADR 0043](adr/0043-safari-rule-updates.md)).

### 3.2 One policy, two consumers

```mermaid
flowchart LR
    DOC[SecurityPolicy document<br/>Release: none; DEBUG: DemoFilterPolicy] --> FCS[FilterConfigurationService]
    DOC --> DCS[DNSProxyConfigurationService]
    FCS -- vendorConfiguration policy --> NF[NetworkFilter: ProviderPolicyLoader → FilterLifecycle]
    DCS -- providerConfiguration policy --> DNS[DNSProxy: ProviderPolicyLoader → DNSPolicyLifecycle]
```

- One key: `ProviderPolicyConfiguration.policyKey = "policy"`. One writer (`ProviderPolicyConfiguration.dictionary(for:)`) and one reader (`ProviderPolicyDocument`), so no untyped dictionary crosses the boundary.
- Both providers use one `ProviderPolicyLoader`: the same rules for the baseline, refusal and revision replay.
- Each provider keeps its own snapshot. For a short time they can hold different revisions: the app saves the two configurations separately, and each provider takes up its own.
- One rule applies at different levels:

| Rule criterion | NetworkFilter | DNSProxy |
|---|---|---|
| Host | The name the process connects by | The name in the DNS query |
| Application | Audit token of the socket | Audit token of the DNS flow |
| Network (CIDR) | Address of the flow | Does not apply to a query |
| Transport and port | Of the flow | Does not apply to a query |
| `deny` action | `.drop()` of the flow | NXDOMAIN; the query never leaves the Mac |
| Audit mode | Allow and record | Forward and record |

### 3.3 Scenarios

#### Turning protection on

```mermaid
sequenceDiagram
    actor U as User
    participant A as WardAxis.app
    participant X as sysextd
    participant S as System Settings
    participant P as NE preferences
    participant E as Extension
    U->>A: Turn On (tab)
    A->>U: Consent dialog
    U->>A: Confirm
    A->>X: activationRequest
    X-->>A: needsUserApproval
    U->>S: Allow, password
    X->>E: start the process
    X-->>A: completed
    A->>A: polling: approved
    U->>A: Filtering / DNS switch
    A->>U: Consent dialog (filter)
    A->>P: saveToPreferences (isEnabled, policy)
    P->>E: startFilter / startProxy
    E->>E: load the policy, open flows
```

#### Policy update while running

1. A new app build holds a new revision of the document.
2. The user opens the tab. The model calls `savePolicy()`.
3. The service saves the document only into its own enabled configuration, and only when it changed.
4. NetworkFilter sees the change through KVO; DNSProxy through `NEDNSProxyConfigurationDidChange` and its own read.
5. Each provider calls `update`. A newer revision applies to new flows and queries. An older one is refused; the policy in force stays.

#### Reading diagnostics

1. The user opens Network Filter → Diagnostics.
2. The app computes the service name and the requirement from its own signature.
3. It opens a connection, calls `diagnostics(reply:)` and waits up to 2 s.
4. The extension checks the app's signature before the delegate runs, reads the recorder and replies.
5. The app checks the size, decodes, invalidates the connection and shows the record.

#### One request with both extensions on

Example with the demo policy (`deny-curl`, `deny-blocked-host`):

| Command | DNSProxy | NetworkFilter | Result |
|---|---|---|---|
| `curl https://blocked.wardaxis.test` | Query for `blocked.wardaxis.test` → NXDOMAIN with EDE 15 | No connection: there is no address | Name resolution fails |
| `curl https://example.com` | Name allowed → forwarded, answer returned | The `curl` flow is dropped by the application rule | Connection fails |
| `dig blocked.wardaxis.test` | NXDOMAIN, `AUTHORITY: 0`, `EDE: 15` | Nothing connects | `status: NXDOMAIN` |
| Browser, `example.com` | Forwarded | Allowed (no rule matches) | The page opens |

The DNS decision comes first and prevents the connection. The filter is the second line: it catches a connection to an address that the process got outside the proxy.

#### Turning off and removal

| Action | Order | Effect |
|---|---|---|
| Configuration switch off | `setEnabled(false)` | The system stops the provider. The extension stays installed |
| Turn Off Network Filter / DNS Protection | Remove the configuration → deactivate the extension | No configuration names a removed extension. A failure of the first step does not stop the second |
| App moved to the Trash in Finder | The OS uninstalls the extensions | The row reads `[terminated waiting to uninstall on reboot]` until the restart |

#### Failures

| Failure | NetworkFilter | DNSProxy | Recovery |
|---|---|---|---|
| No policy saved | Baseline: everything allowed | Baseline: everything forwarded | — |
| Saved policy refused | Every flow dropped. Diagnostics: **None. Every flow is denied** | Every query gets NXDOMAIN | Turn the switch off or remove the configuration |
| Configuration not read | Does not occur: the system hands it to the provider | Every query gets NXDOMAIN; retries back off up to 30 s | The same, or wait for a retry |
| Extension not running, configuration on | Flows are not filtered (the system does not start the provider) | DNS queries get no answer | Turn the configuration off |
| DNS cap reached | — | New flows close, queries over the cap are dropped | Clears by itself; or turn DNS Protection off |
| Resolver silent for 2 s | — | Next try, on the next resolver of the list; `retries` counter | — |
| Every try fails, or 5 s pass | — | SERVFAIL to the app; `timeouts` or `upstreamFailures` counter | — |
| App signature fails the requirement | The extension refuses the XPC connection | — | The app shows `peerRejected` |
| Extension restart | New provider object: empty store, new cache, the policy is read again. The recorder keeps the last error if the process is the same | New object: everything from zero | — |

The full list is in [RECOVERY.md](RECOVERY.md#recover-from-an-invalid-configuration).

### 3.4 State matrix (macOS)

| NetworkFilter | DNS Protection | What happens to traffic |
|---|---|---|
| Off | Off | The system works without WardAxis |
| On | Off | The filter decides every socket flow. DNS takes the system path |
| Off | On | Every DNS query goes through the proxy. Connections are not checked |
| On | On | The proxy decides the DNS query; the filter decides the connection to the resulting address |

iOS and tvOS: no active extension. The app shows the common tabs.

---

## 4. Security

### 4.1 Trust boundaries

| Boundary | Where | What protects it |
|---|---|---|
| TB2 | App ↔ extensions and their data | Consent, exact bundle ID, App Group, Mach service with the group prefix, XPC signing requirements |
| TB4 | The saved configuration as provider input | The document passes the bounded `SchemaCodec` decode and snapshot validation. A refused document blocks everything; it never allows everything |
| TB10 | Network flows and DNS queries ↔ providers | Bounded parsing, a synchronous decision with no IPC, an unknown field applies only a deny, DNS caps |

The boundaries are described in [THREAT-MODEL.md](THREAT-MODEL.md#trust-boundaries).

### 4.2 Entitlements (macOS)

| Bundle | Sandbox | NetworkExtension | Other |
|---|---|---|---|
| App | Yes | `app-proxy-provider`, `content-filter-provider`, `dns-proxy`, `url-filter-provider` | `system-extension.install`, App Group, private and shared Keychain groups |
| NetworkFilter | Yes | `content-filter-provider` | App Group. No outgoing connections |
| DNSProxy | Yes | `dns-proxy` | App Group, `network.client` |
| TransparentProxy | Yes | `app-proxy-provider` | App Group |
| URLFilter | Yes | `url-filter-provider` | App Group |
| SafariWebExtension, MailExtension | Yes | — | App Group |
| Agent | Yes | — | App Group, private and shared Keychain groups |

No bundle accepts incoming connections. The macOS App Group is `<team>.com.agnidia.wardaxis` ([ADR 0002](adr/0002-app-store-signing-identifiers.md) D3).

### 4.3 Log and privacy

- The extensions never log a name, an address, a port or a message byte.
- The issuer chooses policy and rule identifiers, so they are `.private`.
- Refusal reasons and counters are fixed strings, `.public`.
- Each DNS drop reason is written once per run, so a flood of hostile messages cannot flood the log.
- Off Apple platforms the log goes to standard error and the log file, and a `.private` message is redacted in every build ([ADR 0034](adr/0034-cross-platform-readiness.md) D2).
- A log export is the only file of a temporary folder: a new export replaces it, and clearing the log deletes it.

---

## 5. Known limits and unverified points

| Item | Effect | Owner |
|---|---|---|
| Whether DNSProxy can read its own `NEDNSProxyManager` and receives `NEDNSProxyConfigurationDidChange` is not yet verified on the VM | If the read does not work, every query on the Mac is blocked, Release builds included. The DNS step of `scripts/vm/run-checks.sh` checks it | NET-018, VM check |
| Whose audit token a DNS flow carries: the app's or `mDNSResponder`'s | An application rule for DNS may not apply as expected | VM check |
| The proxy reads no answers: a CNAME or DNAME to a denied name resolves | The filter still decides the connection by address | NET-019 |
| Without a configured upstream ([ADR 0036](adr/0036-upstream-resolver-configuration.md)), the proxy trusts the answers of the resolver each app addressed; DoH, DoT, DoQ and Private Relay bypass the proxy either way | Domain policy does not apply to it | Accepted: residual DoH to unknown endpoints, proxies and tunnels (no TLS interception). Partial: lockdown preset #270 (NET-031), see [ENCRYPTED-DNS.md](ENCRYPTED-DNS.md#recommendations) |
| A host allow in the filter trusts the name the process chose ([ADR 0027](adr/0027-content-filter-provider.md) F7) | A hostile process can connect to any address under an allowed name | Open |
| The DNS caps are shared by every process | One process can exhaust them and deny DNS to the others | Open: per-process caps |
| Audit verdicts do not reach the app | Visible in the unified log only | Future work |
| Diagnostics exist for NetworkFilter only | The DNSProxy state is visible in the log only | Future work |
| `DNSPolicyLifecycle` repeats the logic of `FilterLifecycle` | Two copies of the snapshot swap logic | Follow-up of [ADR 0033](adr/0033-dns-domain-policy.md) |
| Whether the content filter sees the DNS proxy's upstream connections, and whom it attributes them to | Unknown whether a filter application rule drops those connections | VM check |

---

## 6. Sources

| Topic | Record |
|---|---|
| Shells, packaging, Mach services | [ADR 0005](adr/0005-extension-shells.md) |
| Identifiers, App Group, Keychain | [ADR 0002](adr/0002-app-store-signing-identifiers.md) |
| System extension activation | [ADR 0025](adr/0025-system-extension-lifecycle.md), [ADR 0029](adr/0029-approval-status-recovery.md) |
| Filter configuration | [ADR 0026](adr/0026-filter-configuration.md) |
| Filter provider, application identity | [ADR 0027](adr/0027-content-filter-provider.md) |
| Policy updates in the filter | [ADR 0028](adr/0028-filter-policy-updates.md) |
| XPC diagnostics | [ADR 0030](adr/0030-provider-diagnostics.md) |
| DNS parsing | [ADR 0031](adr/0031-dns-wire-parsing.md) |
| DNS proxy lifecycle | [ADR 0032](adr/0032-dns-proxy-lifecycle.md) |
| DNS domain policy | [ADR 0033](adr/0033-dns-domain-policy.md) |
| Threat model | [THREAT-MODEL.md](THREAT-MODEL.md) |
| Removal and recovery | [RECOVERY.md](RECOVERY.md) |
| Test Mac and VM | [TEST-DEVICES.md](TEST-DEVICES.md) |
