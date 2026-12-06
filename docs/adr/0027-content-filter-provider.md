# ADR 0027: Content filter provider on macOS

## Status

Accepted on 2026-12-04 (NET-003, #24). Amends [ADR 0005](0005-extension-shells.md) D2 (the NetworkFilter shell now starts) and [ADR 0026](0026-filter-configuration.md) D2 (the saved configuration carries a policy document). For this provider, amends the [ADR 0018](0018-cidr-network-matching.md) D3 row "named host, no address yet": the address is `unknown`, not `.known(nil)` (D3).

Amended on 2026-12-04 (#25): the provider also applies each configuration change while it runs. See [ADR 0028](0028-filter-policy-updates.md).

Amended on 2026-12-06 (#30): `FilterPolicyLoader` and `FilterVendorConfiguration` moved to `WardAxisPolicy` as `ProviderPolicyLoader` and `ProviderPolicyConfiguration`, read through `ProviderPolicyDocument`; the DNS proxy shares them. See [ADR 0033](0033-dns-domain-policy.md) D6.

## Context

The NetworkFilter shell refused `startFilter`, so macOS routed no flow to it (ADR 0005 D2). NET-003 replaces the shell with the provider: it decides each new flow against a local snapshot.

| Constraint | Source |
|---|---|
| Given a deny rule for a test app, when the test app connects, then the flow is dropped | #24 |
| `handleNewFlow` evaluation; no IPC or storage on the decision path; audit mode by default | #24 |
| Keep evaluation within the provider; start in audit mode and validate removal before enforcement | [roadmap 1.1](../../roadmap/01-network-security.md#11-network-extension-infrastructure) |
| Audit-token-derived identity; PID alone is insufficient | [roadmap 1.2](../../roadmap/01-network-security.md) |
| The store is the only decision path; apply `appliedAction`; hand audit-only verdicts to a bounded buffer | [ADR 0022](0022-policy-snapshots.md), [ADR 0023](0023-audit-only-mode.md), [ADR 0024](0024-decision-explanations.md) D4 |
| Map a flow host and address by the provider contract | [ADR 0017](0017-host-name-matching.md) D3, [ADR 0018](0018-cidr-network-matching.md) D3 |
| No snapshot denies | ADR 0022 D4 |
| Policy delivery and live updates | NET-004 (#25), IPC-007 (#75) |

Trust boundary: TB10 (flows into the provider), and TB4 for the policy that reaches it through the saved configuration.

| Threat | Example |
|---|---|
| F1: The decision path waits | `handleNewFlow` asks the app for a policy over XPC, or reads a file, and every connection on the Mac stalls behind it |
| F2: A missing or broken policy cuts the Mac off | The user turns filtering on before any policy exists; the empty store denies every flow, the app's own included |
| F3: A missing or broken policy switches enforcement off without a trace | A corrupted document makes the provider allow everything, and nothing records why |
| F4: A process claims another application's identity | A process reuses the PID of a trusted app, or its signing identifier is read from a path or a name it controls |
| F5: A flow field is misread toward an allow | A host name is parsed as an address, an IP literal is matched as a host, or ICMP is read as port 0 |
| F6: The provider leaks flow content | A log line carries the host or address of a decided flow |
| F7: A process names its own destination | A process connects by an allowed host name, resolved by its own resolver to an address it chooses, and matches a host allow rule (open, D3) |
| F8: The decision path waits on the network | The first flow of a process triggers a certificate or revocation fetch during the signature check; that fetch is a new flow, waiting behind the one being decided |
| F9: A restarted filter keeps the last policy | macOS restarts the provider on the same object; the store still holds the earlier policy, so a removed or broken policy never takes effect |

## Decision

### D1: One store per provider, one decision per flow (F1, F6)

`FlowDecider` (`WardAxisFilter`) holds the provider's `PolicySnapshotStore` and `AuditVerdictBuffer`. `handleNewFlow` reads the flow into a `FilterFlowObservation`, makes one `decide(_:)` call and returns `.allow()` or `.drop()` from `verdict.appliedAction`. The path does no IPC and reads no policy from storage, and it logs nothing. A flow that is not an `NEFilterSocketFlow` is `unreadable`: every field is `unknown`.

### D2: An absent policy starts an audit baseline; a refused one denies every flow (F2, F3)

`startFilter` reads `filterConfiguration.vendorConfiguration[FilterVendorConfiguration.policyKey]`, and `FilterPolicyLoader` acts on it:

Each `startFilter` builds a new `FlowDecider`, with an empty store and an empty identity cache, publishes into it, and only then makes it the one `handleNewFlow` reads (F9). A stop clears it. A flow that arrives while there is none is dropped.

| Saved value | Outcome |
|---|---|
| Absent | Publish `FilterPolicyLoader.baseline`: mode `audit`, `defaultAction` `allow`, no rules, revision 1. Logged at `.public` |
| `Data` that decodes (`SchemaCodec`, bounded in size and depth) and validates as a snapshot (ADR 0022 D1) | Publish it |
| Not `Data`; or out of bounds, malformed, of an unsupported schema version, or invalid | Publish nothing. The empty store denies every flow (ADR 0022 D4). Logged as an error at `.public`, with the schema path only |

Only an absent policy is F2: filtering turned on before any policy exists must not cut the Mac off the network. A policy that is present but refused is F3: the issuer meant to enforce something, and an allow-all fallback would switch every deny rule off without a trace. Failing closed costs connectivity, and the user restores it by turning filtering off ([RECOVERY.md](../RECOVERY.md)).

The baseline is a valid snapshot, so it does not reopen ADR 0023 A3. Revision 1 is the lowest valid revision, so every issued policy replaces it in NET-004. Policies start at revision 2.

The loader runs before `apply(NEFilterSettings(rules: [], defaultAction: .filterData))`, and the audit drain (D5) starts only after `apply` succeeds.

### D3: Flow fields follow the provider contract (F5)

| Source | Field |
|---|---|
| `remoteHostname`, else the name of a `.hostPort(.name)` endpoint | Host: `FlowHost.observed(reportedName:)`. No name source gives `.known(nil)` |
| `.hostPort(.ipv4 / .ipv6)` endpoint | Address: `FlowAddress(bytes:)`; a bad length is `unknown` |
| An IP literal in a `.hostPort(.name)` endpoint, else in `remoteHostname` | Address: `FlowAddress.observed(reported:)` of that text, less the one trailing dot that the host side accepts |
| Only a name, or no endpoint and no name | Address `unknown`. A name never reaches `FlowAddress` |

| `socketProtocol` | `IPPROTO_TCP` → TCP, `IPPROTO_UDP` → UDP, `IPPROTO_ICMP` and `IPPROTO_ICMPV6` → `.known(nil)`; any other value, `0` included, → `unknown`, so transport and port denies still apply |
| `direction` and the port | The service port as `FlowPort`: the remote endpoint port on an outbound flow, the `localFlowEndpoint` port on an inbound one. `.known(nil)` when the transport has no ports; `unknown` with no such endpoint, or when the direction is not reported |

A name with no address is `unknown`, not `.known(nil)` as ADR 0018 D3 allows. The filter decides a flow once, and `.allow()` is final: if the name later resolves into a denied network, the connection is never checked again. `unknown` lets a network deny rule apply and never lets a network allow rule apply. The cost is that such a flow falls under every network deny; on a test Mac, check whether macOS ever delivers a socket flow before it has an address.

The port is the service port in both directions. On an inbound flow the remote port is the peer's ephemeral port, so a rule such as "deny TCP 22" would never stop an incoming SSH connection, and a port range could drop unrelated flows. The address stays the remote one: on an inbound flow it is the peer, so a network rule names who connects. A rule cannot yet say which direction it means; ADR 0020 matches ports only.

The host name is a claim of the connecting process (F7). `remoteHostname` is the name the process connected by, and nothing ties it to the address. A process that resolves names itself, for example over its own DNS-over-HTTPS, can connect "to" an allowed name at an address of its choice. A host allow rule therefore admits any address under a name the process chooses. This is a known gap: checking the name against the system's own DNS answers needs the DNS proxy (NET-018). Until then, a policy that must hold against a hostile process allows by application identity or by network, not by host name alone.

### D4: The application comes from the audit token, cached per process instance (F1, F4)

`AuditTokenIdentityResolver` takes `sourceAppAuditToken`: the process that the system attributes the socket to. A token that is not exactly 32 bytes is an unknown application. `SecCodeCopyGuestWithAttributes(kSecGuestAttributeAudit)` finds the guest, `SecCodeCheckValidity` refuses an invalid dynamic signature, and `SecCodeCopySigningInformation` gives the signing identifier, the Team ID, the platform flag and the `CFBundleIdentifier`.

The signer writes the platform flag and the Team ID into its own CodeDirectory, and an ad hoc signature is valid with any values. `SignatureClaims` therefore checks each claim against a requirement anchored in an Apple certificate, with `SecCodeCheckValidity`:

| Claim | Kept only when the code satisfies |
|---|---|
| Platform binary | `anchor apple` |
| Team ID | `anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate leaf[subject.OU] = "<team>")`. The first branch is the Mac App Store leaf: Apple re-signs those apps, its leaf names no team, and Apple wrote the Team ID. The Team ID must be ten of `A–Z 0–9` before it is placed in the requirement text |

A claim that fails makes the whole identity unknown: the signer lied about who it is. Any failure is `FlowApplication.unknown`, so a deny rule applies and an allow rule never does (ADR 0016 D3).

The cache is keyed by the whole token. The token includes the PID version, so a reused PID misses. It holds at most 256 entries, drops the oldest first, and caches failures too: one token names one process instance, and a flood from one process costs one lookup. The lookup runs outside the cache lock.

A cached identity is kept only while the process stays validly signed. On every cache hit, the resolver reads the kernel's current `CS_VALID` bit for the process (`SecCodeCopySigningInformation` with `kSecCSDynamicInformation`). The kernel clears that bit when the process maps a page that fails its signature, such as an injected unsigned library. A process that fails the check is replaced in the cache by unknown, for good: it never regains trust under the same token. The check reads no code from disk.

The lookup makes one signature check per process (F8). It reads the claims from the signature on disk, and uses them only when the file's cdhash equals the one the kernel holds for the running process (`kSecCodeInfoUnique` with `kSecCSDynamicInformation`); a file swapped after launch therefore cannot lend the process another identity. It then calls `SecCodeCheckValidity` once, with `kSecCSNoNetworkAccess` and a requirement that joins every claim's clause with `and`, each clause in its own parentheses. Code that claims nothing is checked for a valid signature only. No step may use the network: a certificate fetch would be a new flow waiting behind the one being decided.

Residual cost: the first flow of a process waits for the Security framework, which may read the code signature from disk. This is the one storage read on the decision path. It is per process, not per flow, and it reads no WardAxis data.

### D5: Audit-only verdicts are drained off the decision path (F6)

`onAuditOnly` hands each audit-only verdict to the fixed `AuditVerdictBuffer` (ADR 0024 D4). A utility-queue timer drains it every 10 seconds, and `stopFilter` drains it once more. Each verdict is logged as `logDescription` at `.private`, and the dropped count at `.public`. NET-006 (#27) surfaces the counts.

The Release logging preset turns every category off. `startFilter` therefore turns on the `filter` category for the provider process only, so the policy refusal (D2) and the audit records reach the unified log. Its lines carry no flow field.

## Alternatives considered

- **No policy, no baseline: keep ADR 0022 D4.** Strictest. Turning filtering on before a policy exists cuts the Mac off the network, the app included (F2). Rejected.
- **Baseline only, no delivery in #24.** Smallest change. The acceptance case cannot be checked on a device until NET-004. Rejected.
- **Read the policy from the App Group container at start.** Survives app removal. Needs file protection and integrity (A2, TM2; roadmap ADR-003, ADR-011). Deferred to the snapshot-persistence work.
- **Ask the app over XPC.** Live and simple. IPC on or near the decision path (F1), and the provider must not depend on the app running. Rejected; IPC-007 delivers updates off the path.
- **Pause each new flow and resolve its identity asynchronously.** No signature read on the callback. Every first flow of a process is paused and resumed, which adds latency and a second code path. Rejected for now; revisit if profiling shows stalls.
- **Trust the platform flag and Team ID as signed.** No requirement check. An ad hoc signature can claim `com.apple.Safari` as a platform binary or any team's ID, and earn that application's allow rules (F4). Rejected.
- **Fall back to the audit baseline for a refused policy too.** The Mac stays online whatever the document holds. A policy that a provider cannot read, such as a newer schema version, would switch every deny rule off without a trace (F3). Rejected.
- **`sourceAppIdentifier` instead of the audit token.** No Security framework call. It carries no Team ID, so a matcher's Team ID pin is always unknown. Rejected (F4).
- **Cache by PID.** Smaller key. A reused PID inherits the identity of the exited process (F4). Rejected.

## Consequences

- Turning filtering on now starts a running provider. Without a policy it only observes: the audit baseline allows every flow. With a policy it cannot read, it denies every flow until the user turns filtering off or a valid policy is saved.
- The app saves the policy document under `FilterVendorConfiguration.policyKey` and no other key. Release builds save none yet. A DEBUG build launched with `-WardAxisDemoFilterPolicy` saves `DemoFilterPolicy`, which denies `/usr/bin/curl`, to check the acceptance case on a test Mac.
- A configuration change reaches a running provider at once ([ADR 0028](0028-filter-policy-updates.md)).
- A host allow rule trusts a name the process chose (F7). It holds against a well-behaved app, not against a hostile one, until NET-018 ties names to the system's DNS answers.
- Open: persistence and integrity of the snapshot (A2, TM2), signed policies (#146).
- The provider reports its state, active policy and last error to the app over a read-only XPC channel ([ADR 0030](0030-provider-diagnostics.md)).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `SignatureClaimsTests` (`WardAxisFilter`) | Unit tests | A platform claim without `anchor apple` and a team claim without its certificate make the identity unknown; both claims are checked in one call and both must hold; code that claims nothing is checked for a valid signature only; a combined requirement keeps each clause in parentheses; verified claims are kept; malformed Team IDs never reach the requirement language | D4 |
| `FlowDeciderTests` (`WardAxisFilter`) | Unit tests | The #24 acceptance case: an enforce policy with a deny rule for curl drops curl and allows another app; audit records the deny in the buffer and allows; the baseline allows and records nothing; no snapshot denies; a missing or malformed token applies a deny rule and never an allow rule; a restart on a new decider with no saved policy drops the last policy and runs on the baseline | D1, D2, D4, D5 |
| `FilterFlowObservationTests` | Unit tests | Each D3 row: name and bytes; IPv6; no name; an IP literal in the endpoint or the name, also with a trailing dot, and preferred to a resolved name; a name alone gives an unknown address; an outbound flow takes the remote port and an inbound one the local port; an inbound flow without a local port, or an unreported direction, has an unknown port; malformed, oversize and invalid A-label names; bad byte lengths; ICMP and ICMPv6; protocol 0, SCTP and out-of-range values as unknown; unreported protocol and endpoint; a flow that is not a socket flow | D3 |
| `AuditTokenIdentityResolverTests` | Unit tests | Known and unreadable tokens; one lookup per token, failures included; every cache hit re-checks validity, and a process that loses it becomes unknown for good; a new PID version misses; the bound and oldest-first eviction; capacity clamp; concurrent callers stay within the bound | D4 |
| `CodeSignatureLookupTests` | Unit tests against the Security framework | Every requirement text, the combined one included, compiles, and the team text carries the Mac App Store leaf branch; the audit token size; a live process that resolves passes the validity re-check; a token of no process is unresolved | D4 |
| `FilterPolicyLoaderTests` | Unit tests | A valid vendor policy; the baseline's mode, action and revision; only an absent document starts the baseline; not data, empty, malformed, oversize, newer-schema and invalid documents publish nothing, and the provider then denies every flow; a store that already holds a snapshot keeps it, also against an older vendor revision; the log line holds no document content | D2 |
| `FilterConfigurationServiceTests` (app) | Unit tests | No document saves no vendor configuration; a document is saved under the policy key only; the demo policy needs its launch argument and replaces the baseline | D2 |
| `scripts/vm/run-checks.sh` | Manual step on the test VM | The baseline allows curl; the demo deny policy drops curl with a connection-level error while a control connection by `nc` succeeds and Safari still connects; `check-logs.sh` shows the policy line and fixed error names only | D1, D2, D5 |
