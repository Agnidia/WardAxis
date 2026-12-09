# ADR 0036: Upstream resolver configuration

## Status

Accepted on 2026-12-07 (NET-021, #33).

Amended on 2026-12-08 (NET-022, #34): the choice carries the whole list, a query tries it in order, at most 3 times in 5 s, and gets SERVFAIL when the tries end. A policy lists at most 3 resolvers, down from 4, so every entry can be tried. See [ADR 0037](0037-dns-timeout-retry.md) D1 to D4; the first-entry and "times out as before" sentences of [D3](#d3-every-query-goes-to-the-first-configured-resolver-with-no-fallback-u1-u4-u8) no longer hold.

Amended on 2026-12-08 (#35): the DoH and DoT deferral (NET-023) is analyzed in [ENCRYPTED-DNS.md](../ENCRYPTED-DNS.md); the follow-ups are #269 to #272 (NET-030 to NET-033).

## Context

The DNS proxy of [ADR 0032](0032-dns-proxy-lifecycle.md) sends each query to the resolver the app addressed (D5), and D6 defers the choice of an upstream to NET-021. Its acceptance criterion is: *given a configured resolver, when a query is made, then it uses that resolver*. Retry and failover are NET-022. DoH and DoT are NET-023.

| Constraint | Source |
|---|---|
| The filter and the DNS proxy read one policy document from `providerConfiguration["policy"]` | [ADR 0033](0033-dns-domain-policy.md) D6 |
| A policy is decoded only through `SchemaCodec`: bounded, typed, unknown fields and explicit `null` refused | [ADR 0011](0011-versioned-schemas.md), [ADR 0015](0015-policy-schema.md) |
| A refused policy keeps no allow path; a revision not above the active one is refused | [ADR 0022](0022-policy-snapshots.md) D2, D3 |
| Before the first App Store release v1 is redefined in place, with no compatibility path | ADR 0011 Consequences, ADR 0015 D5, AGENTS.md |
| The cache keys on the resolver, so a hostile resolver fills only its own key space | [ADR 0035](0035-dns-answer-cache.md) D2 (C2) |
| `WardAxisPolicy` and `WardAxisDNS` stay portable to Linux and Windows | [ADR 0034](0034-cross-platform-readiness.md) |

Trust boundary: TB4 (saved configuration) for the setting, TB10 (network flows and NE providers) for its use. See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| U1: An app picks its own resolver | A process sends its lookups to a resolver it controls, and that resolver answers a blocked name's alias with any address |
| U2: A malformed setting is half applied | A resolver given as a host name makes the proxy look up its own resolver, through itself |
| U3: The resolver and the policy drift apart | A policy update changes the rules, and a query in flight is decided by the new rules but sent to the old resolver, or the other way round |
| U4: A failure falls back to the app's choice | The configured resolver does not answer, and the proxy quietly sends the query to the resolver the app addressed |
| U5: Answers bleed between resolvers | An answer from the app-addressed resolver, cached before the setting arrived, is served as if the configured resolver gave it |
| U6: An unbounded or degenerate list | A document lists thousands of resolvers, or `0.0.0.0`, a multicast group or the broadcast address |
| U7: A squatted local resolver | A policy names `127.0.0.1:53`, the intended local forwarder is not running, and an unprivileged process binds the port and answers every app's lookups |
| U8: Contact under deny-all | With no policy snapshot, a TCP flow still opens a connection to the resolver the app addressed |

## Decision

### D1: The resolvers are an optional field of `SecurityPolicy` (U3)

`SecurityPolicy.dnsResolvers` is an optional array of `DNSResolverEndpoint { address, port }`. When the field is absent, the proxy keeps the resolver the app addressed (ADR 0032 D5). The field rides in the same document as the rules. It shares their revision, their replay refusal and their deny-all on refusal, and the compiled `PolicySnapshot` carries it. `DNSQueryDecision.upstreamChoice` reads it from the same snapshot as the verdict, so one query is decided and sent under one revision. The choice has three states: `configured` (the first entry), `addressed` (no entry, or an audit policy) and `none` (no snapshot: contact no resolver, U8). An audit policy records and never changes traffic ([ADR 0023](0023-audit-only-mode.md)), so its resolvers are not applied. The rule that turns the choice into an endpoint, with no fallback, is in `WardAxisDNSPolicy`, so `swift test` covers it; the extension only converts `DNSResolverEndpoint` to `NWEndpoint`. The content filter decodes the field and does not use it.

### D2: Strict validation, no defaults (U2, U6, U7)

| Field | Rule |
|---|---|
| `dnsResolvers` | 1 to `PolicyLimits.maximumDNSResolvers` (3, [ADR 0037](0037-dns-timeout-retry.md) D2) entries; no duplicate address and port pair. An explicit `null` or an empty array is refused, so absence is the only way to mean "the app's resolver" |
| `address` | A canonical IPv4 or RFC 5952 IPv6 literal (`FieldRules.isCanonicalIPv4`, `isCanonicalIPv6`). A host name, a zone, an IPv4 tail, octal or hex forms are refused (`malformedAddress`). An IPv4-mapped IPv6 literal is refused: it must be written as IPv4. These are refused as `outOfRange`: IPv4 `0.0.0.0/8`, loopback `127.0.0.0/8`, link-local `169.254.0.0/16`, multicast `224.0.0.0/4` and `240.0.0.0/4` (which holds the broadcast address); IPv6 `::`, `::1`, link-local `fe80::/10` and multicast `ff00::/8`. A link-local address needs a zone, which is refused. A loopback resolver can be squatted by any local process (U7). Private addresses are allowed |
| `port` | Required, 1 to 65535 (`FieldRules.isPort`). No default of 53, because a default is a value the issuer never wrote (ADR 0015) |

A violation refuses the whole document, and the proxy denies every query as for any refused policy (ADR 0033).

### D3: Every query goes to the first configured resolver, with no fallback (U1, U4, U8)

Entries are in preference order. NET-021 uses the first entry; NET-022 adds failover over the rest. The UDP relay sends each query to the configured resolver and writes the answer back to the endpoint the app addressed, so the app sees the reply it expects. The TCP relay opens its one upstream connection only for the first query it forwards, and pins the flow to that query's choice. A blocked query or a cache hit is answered locally before any connection exists, so an unreachable resolver does not stop NXDOMAIN answers, and `none` never opens a connection (U8). A policy update never moves an open TCP flow: a later query decided on a different choice is dropped (`upstreamChanged`) and the flow closes, so the client reconnects under the new policy. The check runs before the cache lookup, because the key holds the pinned endpoint (D4). A configured resolver that cannot become an endpoint drops the query (`upstreamUnusable`). The port check of ADR 0032 D5 stays on the port the app addressed, so only DNS is redirected. A configured resolver that does not answer times out as before (5 s). The proxy never sends the query to the resolver the app addressed instead.

### D4: The cache keys on the resolver actually queried (U5)

The cache key (ADR 0035 D2) holds the endpoint the query went to, not the one the app addressed. Answers from the configured resolver and from an app-addressed resolver never share a key, and a change of resolver starts a fresh key space.

## Alternatives considered

- **A separate resolver document under its own `providerConfiguration` key and `SchemaKind`.** It keeps the policy about flows only. Rejected (U3): it needs its own revision and replay handling, and the resolver could change apart from the rules that assume it.
- **Host names for resolvers.** They are easier to write. Rejected (U2): the proxy would resolve its own upstream through itself or through a resolver nobody chose.
- **Fall back to the app's resolver when the configured one fails.** It keeps DNS working. Rejected (U4): an app that can make the configured resolver fail, or one that waits for a failure, gets its own resolver back.
- **One resolver object instead of a list.** It is simpler now. Rejected: NET-022 failover would redefine the schema; a bounded list with a stated order costs nothing today.
- **A default port of 53.** Rejected: ADR 0015 refuses defaults the issuer never wrote.
- **Allow a loopback resolver for a local forwarder.** It supports tools such as a local DNSCrypt proxy. Rejected for now (U7): nothing proves that the process on the port is the intended forwarder. NET-023 can revisit it with an authenticated transport.
- **Apply the resolvers in audit mode too.** It lets a rollout test the resolver. Rejected: an audit policy must not change traffic, and an unreachable resolver would cut DNS during a trial.
- **Connect TCP at flow start.** It is simpler. Rejected (U8): it contacts a resolver before any query is allowed, and an unreachable resolver stops local NXDOMAIN answers.

## Consequences

- With a configured resolver, an app that addresses its own resolver over port 53 gets the configured one. DoH, DoT and lookups that bypass the proxy stay open (NET-023, THREAT-MODEL).
- Changing the resolver needs a new policy revision; the same revision with a different resolver is `.unchanged`.
- One unreachable resolver means no DNS for proxied lookups until NET-022. Turning off DNS Protection restores system DNS.
- A configured resolver takes every proxied lookup. Split DNS (VPN match domains, `/etc/resolver`), captive portals and local names such as `.home.arpa` stop resolving, and internal names go to that resolver. Per-domain resolvers are open work (THREAT-MODEL).
- Plain DNS to a remote public resolver crosses more networks than DNS to the LAN resolver, so more on-path hosts can try to spoof an answer. The exchange check (ID and byte-identical question) is the defence until DoT or DoH (NET-023).
- The upstream connection carries the app's metadata (`setMetadata`). If the content filter sees that traffic, a filter rule in the same policy that denies the app's traffic to the configured resolver also stops the app's DNS. The VM check confirms whether the filter sees it.
- The consent text and [PRIVACY.md](../PRIVACY.md) say that lookups go to the server the policy names, or else to the one the app chose.
- The app has no UI for the setting; it arrives with the policy (NET-004). In DEBUG, `-WardAxisDemoUpstreamResolver` gives the demo policy revision 4 with `1.1.1.1:53`. A running provider applies it at once; going back to the plain demo (revision 3) is refused as a replay until DNS Protection is turned off and on.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `DNSResolverPolicyTests` (`WardAxisPolicy`) | Test | Valid lists; host names, non-canonical and degenerate addresses, bad ports, `null`, empty, too many, duplicates, unknown fields refused | D1, D2 |
| `ProviderPolicyLoaderTests` | Test | A revision bump changes the resolver; the same revision is `.unchanged`; a replay keeps the old resolver | D1 |
| `DNSPolicyLifecycleTests` (`WardAxisDNSPolicy`) | Test | The decision's choice comes from its own snapshot: `configured`, `addressed` for the baseline and for audit, `none` for a refused or stopped policy; the endpoint rule never falls back; pinned choices compare equal only when the same | D1, D3 |
| `DNSAnswerPathTests` | Test | An answer stored under one resolver is not served under another | D4 |
| `run-checks.sh` step 15 ("test on vm", `-WardAxisDemoUpstreamResolver`) | Manual | `dig TXT o-o.myaddr.l.google.com`, which returns the address of the resolver that asked, shows the system resolver before revision 4 and a Cloudflare address after it, over UDP and TCP; `example.com` answers; the denied name stays blocked; the provider keeps its PID. A lookup addressed to another server, such as `dig @192.0.2.1`, cannot show this: the proxy sees only lookups sent to the system resolver | D1, D3 |
