# ADR 0033: Domain policy in the DNS proxy

## Status

Accepted on 2026-12-06 (NET-018, #30).

Amended on 2026-12-06 (#31): the proxy now decides every CNAME target in an answer, so the alias gap below is closed. See [ADR 0035](0035-dns-answer-cache.md) D5.

## Context

The DNS proxy of [ADR 0032](0032-dns-proxy-lifecycle.md) passes every query on. It enforces no policy. NET-018 must decide each query against the policy snapshot with the host matching of NET-009, and its acceptance criterion is: *given a blocked domain, when it is queried, then a blocked response is returned*. ADR 0031 and ADR 0032 D6 hand two items to this ticket: the `DNSName.labels` → `FlowHost` converter and the treatment of underscore labels.

| Constraint | Source |
|---|---|
| Host names match in one canonical form, `*.x` on a label boundary only, never its apex | [ADR 0017](0017-host-name-matching.md) |
| A DNS query has no address; a network criterion does not match it | [ADR 0018](0018-cidr-network-matching.md) |
| One snapshot store per component; an older or equal revision is refused; no snapshot means deny | [ADR 0021](0021-priority-rule-resolution.md), [ADR 0022](0022-policy-snapshots.md) |
| An audit-mode policy or rule records the verdict and allows | [ADR 0023](0023-audit-only-mode.md), [ADR 0024](0024-decision-explanations.md) |
| Map raw labels, not a joined string; refuse a dot inside a label, raw non-ASCII bytes and the root name; act only on opcode 0, class IN and one question | [ADR 0031](0031-dns-wire-parsing.md) Consequences, D4 |
| `WardAxisDNS` keeps no dependencies, so it stays small enough to fuzz and audit | [ADR 0031](0031-dns-wire-parsing.md) |
| The provider logs no name, address or message bytes | [ADR 0032](0032-dns-proxy-lifecycle.md) D5 (T7) |
| An extension's graph is built in `main.swift` and handed over once | [ADR 0030](0030-provider-diagnostics.md) D2 |

Trust boundary: TB10 (network flows and NE providers). See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| N1: A name trick evades a host rule | A query for `ads.example` sent as `ADS.example`, with a label `ads.example` that holds a literal dot, as raw UTF-8 bytes that IDNA maps to `ads.example`, or with two questions |
| N2: The blocked answer is evaded or retried elsewhere | REFUSED makes a stub resolver try the next server, which the proxy then also sees, but a resolver outside the proxy (DoH) answers instead |
| N3: Fail-open on the policy | A refused, missing or unreadable policy leaves the proxy forwarding every query |
| N4: Over-blocking turns the proxy into a denial of service | A deny rule on a port, a network or an underscore name blocks every lookup on the Mac |
| N5: A block leaks the name | The provider logs which name it blocked, and the name ends up in a sysdiagnose |
| N6: A blocked answer is cached past the policy | A negative answer with a long TTL keeps a domain blocked after the rule is removed |

## Decision

### D1: The converter maps raw labels (N1)

`FlowHost.observed(dnsLabels:)` in `WardAxisPolicy` takes the labels as byte arrays, so `WardAxisPolicy` gets no dependency on `WardAxisDNS`.

| Input | Result |
|---|---|
| The root name, an empty label, a label longer than 63 bytes, a joined name longer than 253 bytes (`SchemaLimits.maximumHostNameLength`) | `.unknown` |
| A label with `0x2E` or a byte outside `A–Z a–z 0–9 - _` | `.unknown` |
| An `xn--` label that fails the Punycode round trip of ADR 0017 | `.unknown` |
| A joined name that reads as an IP literal | `.known(nil)` (no host) |
| Otherwise | `.known(host)`, ASCII lowercased, labels joined with `.` |

The converter never takes the IDNA path: the proxy matches the name the resolver gets, not a name that UTS 46 maps to.

### D2: Underscore labels are hosts for matching (N4)

ADR 0031 left `_` labels (SRV, DKIM, DMARC, DDR) to this ticket. The DNS converter admits `_`, and only this converter can make such a `FlowHost`. Policy patterns stay letters, digits and hyphens. So an exact rule never matches an underscore name, and `*.ads.example` matches `_dmarc.ads.example` on the label boundary. An unknown host would make every host deny rule apply to every SRV and TXT lookup on the Mac.

### D3: The flow a query presents (N4)

| `PolicyFlow` field | Value | Why |
|---|---|---|
| `host` | The D1 result | The only fact a query carries |
| `address` | `.known(nil)` | ADR 0018: a query is not a connection |
| `transport`, `port` | `.known(nil)` | Those rules decide connections in the filter. As `.unknown`, a deny rule on any port would block every lookup |
| `application` | From the flow's audit token through `AuditTokenIdentityResolver` (ADR 0016); `.unknown` without a token | A missing token fails closed: a deny rule with an application criterion applies |

A consequence: a deny rule that names a host together with a port, a transport or a network never blocks the lookup of that host. The filter decides the connection that follows. Only a rule whose criteria a query can meet (host, application, or both) blocks a lookup.

The provider acts on `PolicyVerdict.appliedAction`. An audit-mode policy or rule forwards the query and records the verdict in an `AuditVerdictBuffer`.

### D4: The blocked answer is NXDOMAIN with EDE 15 (N2, N6)

`DNSBlockedResponse.nxdomain(answering:)` in `WardAxisDNS` builds the answer from the parsed query.

| Field | Value |
|---|---|
| ID, opcode, RD, CD, question | Copied (CD per RFC 4035 §3.2.2); the question is re-emitted from the labels, uncompressed, so the D5 exchange check of ADR 0032 still matches it byte for byte |
| QR, RA, AA, RCODE | 1, 1, 0, 3 (NXDOMAIN) |
| Answer and authority | None. No SOA, so RFC 2308 gives the answer no negative TTL to cache |
| Additional | Only when the query had OPT: one OPT record, UDP size 1,232, DO copied, and the Extended DNS Error option with info code 15 "Blocked" (RFC 8914) and no text |

The query is answered locally and never reaches the upstream resolver. UDP writes the answer to the flow. TCP writes the framed answer through the same serialized writer as upstream answers, so frames never interleave, and a blocked query opens no entry in the open-query table and takes no exchange budget.

### D5: Only an admitted query is decided (N1)

`DNSExchangeCheck.query(_:)` is the one strict check. It applies every rule of ADR 0032 D5 and also refuses an opcode other than 0 (`unsupportedOpcode`) and a class other than IN (`unsupportedClass`). It returns a `DNSAdmittedQuery`: the parsed message and its identity from one parse. `DNSBlockedResponse.nxdomain(answering:)` takes only that type, so an answer is never built for a query that was not admitted. The weaker check of ADR 0032 is removed. A refused query is dropped and counted, as in ADR 0032 D5.

### D6: Policy delivery fails closed (N3)

The app saves the policy document in `NEDNSProxyProviderProtocol.providerConfiguration` under the key `policy`, the same document and key as the filter's vendor configuration. `ProviderPolicyDocument` (`absent`, `document`, `notData`) is the one typed reader of that dictionary and `ProviderPolicyConfiguration` its one writer, so no untyped dictionary reaches the loader. `DNSProxyConfigurationService.savePolicy()` re-saves it only when the configuration is enabled and the document changed.

`NEDNSProxyProvider` has no `protocolConfiguration`, so the provider reads its own `NEDNSProxyManager` in `startProxy` and again on `NEDNSProxyConfigurationDidChange`. `DNSPolicyLifecycle` mirrors `FilterLifecycle`:

| Configuration | Result |
|---|---|
| No document | The audit baseline: every query forwarded and recorded |
| A document that decodes and compiles | Published; an older or equal revision is refused and the active snapshot stays |
| A document that is refused | No snapshot: every query gets NXDOMAIN |
| The manager cannot be read at start (an error, or no answer within 5 s) | No snapshot: every query gets NXDOMAIN, and the log carries a fixed reason. The provider reads again after 1, 2, 4, 8, 16 and then every 30 s, and starts normally on the first success. A user who cannot wait turns DNS protection off ([RECOVERY.md](../RECOVERY.md)) |
| The manager cannot be read on a change | The policy in force stays; it was already validated |

The provider's own read posts `NEDNSProxyConfigurationDidChange` too. The provider ignores the notifications its own read causes, as the app does (ADR 0026), so a reload cannot trigger the next one. The cost is the app's: a change saved inside that window (about 1 s) is taken up at the next change or the next start, not at once. `DNSProxyStatistics` counts reloads, failed reads and retries.

The loader moves from `WardAxisFilter` to `WardAxisPolicy` as `ProviderPolicyLoader` and `ProviderPolicyConfiguration`, so both providers share one fail-closed load path.

### D7: Where the code lives

`WardAxisDNSPolicy` is a new target of the `WardAxisDNS` package. It depends on `WardAxisDNS` and `WardAxisPolicy` only, and holds `DNSQueryDecider` and `DNSPolicyLifecycle`. The decider takes the application as a `FlowApplication`, so the tvOS packet tunnel (NET-025) can reuse it with an unknown application. The `WardAxisDNS` target keeps no dependencies.

The DNSProxy extension resolves the audit token with `AuditTokenIdentityResolver` from `WardAxisFilter`. Each provider object owns its own lifecycle and one start task: the task subscribes to change notifications, reads the configuration, and only then opens the flows. `stopProxy` cancels that task and waits for it before it stops the lifecycle, so a stop during the start read leaves nothing running. The write-once slot of ADR 0030 D2 holds only objects that live as long as the process.

### D8: A block is counted, not named (N5)

The provider counts blocks (`DNSProxyStatistics.blocked`) and logs the fixed message `DNS query blocked`. A block's log line never holds the name, the rule or the application. Audit-only verdicts are logged with their rule and policy identifiers at `.private`, as in the filter (ADR 0024); they never hold the name.

## Alternatives considered

- **REFUSED.** Simple, and RFC 8914 allows EDE on it. But many stub resolvers then try the next server, and the block becomes a delay. Rejected (N2).
- **A sinkhole answer, `0.0.0.0` or `::`.** Common in ad blockers. But the app then connects to an unroutable address and waits, a type other than A or AAAA needs its own NODATA rule, and a cached positive answer outlives a rule change. Rejected (N2, N6).
- **NXDOMAIN with a synthesized SOA.** Gives clients a negative TTL. It also invents a zone the proxy does not serve, and the TTL keeps the block after the rule goes. Rejected (N6).
- **`_` labels unknown.** The strictest reading of ADR 0031. But every host deny rule would then block every SRV, DKIM and DDR lookup. Rejected (N4).
- **Transport and port as UDP or TCP and 53.** True of the query packet. But a rule such as "deny UDP 53 to the internet" would then block every lookup through the proxy, which is the opposite of its intent. Rejected (N4).
- **A second copy of the filter's loader in the DNS target.** No move needed. But two copies of a fail-closed path drift apart. Rejected (N3).
- **Put the decider in `WardAxisDNS`.** One target fewer. But the parser package then depends on the policy engine, and ADR 0031 keeps it dependency-free. Rejected.

## Consequences

- The DNS proxy now enforces domain policy. Release builds save no policy document yet, so the provider runs the audit baseline and blocks nothing until a policy source ships. The routing switch still has no second confirmation (ADR 0032 D3). The ticket that first saves an enforcing policy in Release revisits that.
- After a refused or removed policy the lifecycle starts a fresh store, so the next accepted revision may be lower than the one refused. This is the same as `FilterLifecycle` ([ADR 0028](0028-filter-policy-updates.md)).
- Which process the audit token names for a lookup (the app, or `mDNSResponder` on its behalf) decides whether application rules can apply to lookups at all. The VM run records it. When the token names `mDNSResponder`, application rules match only rules written for it, and host rules carry domain policy.
- An allowed name whose answer is a CNAME or DNAME to a denied name resolved, because the proxy did not read answers. NET-019 closed this gap for CNAME and DNAME: [ADR 0035](0035-dns-answer-cache.md) D5 decides every CNAME target. The TargetName of an SVCB or HTTPS record stays open.
- `DNSPolicyLifecycle` repeats the swap logic of `FilterLifecycle` (a refused or removed policy swaps in a new store). One generic provider lifecycle in `WardAxisPolicy` is a follow-up; until then both share `ProviderPolicyLoader` and the same tests.
- ADR 0027 F7 stays open: a host allow rule in the filter still trusts the name the process chose. Tying connection names to the proxy's answers needs answer-to-flow correlation, which is not in this ticket.
- Without a configured resolver ([ADR 0036](0036-upstream-resolver-configuration.md)), the proxy trusts the resolver each app addressed. It sees no DoH or DoT (NET-023). An app with its own resolver bypasses the block.
- `PRIVACY.md` and the consent text `dnsProxy.confirm.message` state that the provider blocks lookups the policy denies.
- The DNSProxy target links `WardAxisDNSPolicy`, `WardAxisPolicy`, `WardAxisFilter` (for the audit token resolver) and `WardAxisCore` in addition to ADR 0032's set.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `WardAxisPolicy` converter tests | Test | Case, root, empty and 64-byte labels, a dot inside a label, non-ASCII bytes, valid and invalid `xn--`, IP-literal names, `_` names against exact and wildcard rules | D1, D2 |
| `WardAxisDNS` `DNSBlockedResponse`, `DNSExchangeCheck` and `DNSQueryAdmission` tests | Test | Byte layout with and without OPT, EDE 15, the answer passes `DNSExchangeCheck.response`; opcode, class and question-count refusals | D4, D5 |
| `WardAxisDNSPolicy` tests | Test | Blocked domain answers NXDOMAIN (acceptance), wildcard, audit mode forwards and records, refused or unreadable document blocks all, absent document forwards, replay refused, port and network rules do not block lookups, app rule without a token blocks | D3, D6 |
| `ProviderPolicyLoader` tests (moved from `WardAxisFilter`) | Test | Baseline, refusal, replay, reset | D6 |
| `DNSProxyConfigurationServiceTests`, `DNSProxyViewModelTests` | Test | `providerConfiguration` holds the document; re-save only when enabled, own and changed; the tab saves at load | D6 |
| `scripts/vm/run-checks.sh` DNS step with the DEBUG demo policy | Manual | `.test` is NXDOMAIN at every resolver, so the check reads what only the proxy sends: before the demo policy the answer has the root SOA (`AUTHORITY: 1`); after it, over UDP and TCP, NXDOMAIN with `AUTHORITY: 0` and EDE 15, and the log holds `DNS query blocked`. `example.com` answers, the PID stays, reloads stay bounded, `check-logs.sh` finds no name. This also proves the provider reads its own `providerConfiguration` and gets the change notification | D4, D6, D8 |
