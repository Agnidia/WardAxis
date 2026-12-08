# ADR 0035: DNS answer cache and alias policy

## Status

Accepted on 2026-12-06 (NET-019, #31).

Amended on 2026-12-07 (#32): an A or AAAA answer must fit its question, and a TCP answer that does not fit gets SERVFAIL. See [D7](#d7-the-answer-section-of-an-a-or-aaaa-answer-fits-its-question-c10).

## Context

The DNS proxy of [ADR 0032](0032-dns-proxy-lifecycle.md) sends every allowed query upstream, and [ADR 0033](0033-dns-domain-policy.md) decides policy on the question only. NET-019 adds a bounded answer cache. Its acceptance criterion is: *given a cached answer, when its TTL expires, then the next query goes upstream*. ADR 0033 names NET-019 as the owner of one known gap: an allowed name whose answer is a CNAME to a denied name still resolves. The cache must parse answers anyway, so this ADR closes that gap too.

| Constraint | Source |
|---|---|
| Every message passes the parser; a response must carry the query's ID and a byte-identical question | [ADR 0031](0031-dns-wire-parsing.md), [ADR 0032](0032-dns-proxy-lifecycle.md) D5 |
| Opaque RDATA can hold compression pointers into the original message, so it must not be re-emitted into another message | `DNSRecordData.opaque` |
| A cache keys on the canonical name, never on bytes that differ only by case | `DNSName` |
| A denied query is answered NXDOMAIN locally and never goes upstream | [ADR 0033](0033-dns-domain-policy.md) D4 |
| `WardAxisDNS` has no dependencies, is portable to Linux and Windows, and is shared with the tvOS tunnel (NET-025) | [ADR 0031](0031-dns-wire-parsing.md), [ADR 0034](0034-cross-platform-readiness.md), roadmap §1.4 |
| The provider logs no name, address or message bytes | ADR 0032 D5 (T7) |
| The consent text says what the provider sees and keeps | [PRIVACY.md](../PRIVACY.md) |

Trust boundary: TB10 (network flows and NE providers). See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| C1: Cache poisoning | A resolver answers `evil.example` with an additional A record for `bank.example`, and a later query for `bank.example` gets that address from the cache |
| C2: Cross-resolver bleed | App A addresses a hostile resolver; app B, which addresses its own resolver, gets A's answer from the cache |
| C3: Unbounded memory | A process looks up millions of unique names, and the cache grows until the provider is killed |
| C4: A stale answer | An answer is served after its TTL, or a wall-clock change extends its life |
| C5: A cached answer bypasses policy | A name is cached while allowed, a rule then denies it, and the cache still answers |
| C6: An alias evades a host rule | `allowed.example` is a CNAME to `denied.example`, and the app connects to the denied host's address |
| C7: A client-bound answer reaches another client | An answer that carries a DNS cookie or an ECS scope for app A is served to app B |
| C8: A side channel between apps | App B times its own lookup of a name and learns that app A looked it up a moment ago |
| C9: A cached answer breaks the client's checks | The cached question has a different case than a DNS 0x20 query, or the cached answer is larger than the client's UDP buffer |
| C10: The answer does not fit the question | An answer with the right ID and question carries A records for an AAAA query, or an address for an owner outside the CNAME chain; the client uses it, and the cache serves it under the AAAA key |

## Decision

### D1: Order on every admitted query (C5, C6)

| Step | Rule |
|---|---|
| 1 | `DNSExchangeCheck.query`, then policy on the question (ADR 0033). A block answers NXDOMAIN, and the cache is never read |
| 2 | Cache lookup. A hit is patched (D4); a miss goes upstream as in ADR 0032 |
| 3 | Every answer, fresh or cached, passes `DNSExchangeCheck.response` against the query's identity. For a cached answer this is a self-check: a patch that does not parse or match is a miss |
| 4 | A fresh answer that meets the store rules (D3) is stored. It is stored before step 5, because step 5 depends on the app and the cache is shared (D6) |
| 5 | The alias check (D5). A block answers the query's NXDOMAIN |

Policy runs on every serve, so a rule change applies at once and the cache needs no flush. `DNSQueryDecision` resolves the application and captures the policy snapshot once per query (`PolicySnapshotStore.decide(_:on:)`), so the question and its aliases are decided by the same policy revision for the same app. When the lifecycle swaps its decider (a refused or reset policy) or stops while an answer is pending, the decision is no longer current, and the answer gets NXDOMAIN (`policyChanged`, counted as a block): what the deny-all policy would answer, without making the client wait. `DNSAnswerPath` in `WardAxisDNSPolicy` holds this order (`prepare` before the exchange, `complete` after it), so `swift test` covers it; the relays keep only the I/O and the counters.

### D2: Key and bypass (C2, C7, C9)

`DNSAnswerCache<Resolver>` in `WardAxisDNS` is generic over the resolver identity; the macOS relays use `NWEndpoint`. The key (`DNSCacheKey`) is:

| Field | Why |
|---|---|
| Resolver endpoint and the flow's network interface | A hostile resolver fills only its own key space (C2); split DNS can put one private resolver address behind both a VPN and the LAN |
| Question name, ASCII lowercase | One entry per name, whatever case the client sends |
| Type, class | — |
| RD, CD | The answer depends on them. AD is not in the key: in a query it only asks for the bit, and in a response it is the resolver's statement, carried as received |
| EDNS present, and the OPT flags and version (the DO bit among them) | A client without EDNS must not get an OPT record; DO adds DNSSEC records |

A query bypasses the cache (no lookup, no store) when its OPT record carries any option (cookie, ECS, padding: each can bind the answer to one client, C7), when its type is ANY, AXFR or IXFR, or when it carries answer or authority records or more than one OPT record. On a TCP flow, a query whose ID and question are already open bypasses too: the first matching answer could belong to the other query.

### D3: Store rules and bounds (C1, C3, C7)

| Rule | Value |
|---|---|
| Stored | RCODE 0, TC clear, at least one answer record, every non-OPT record with a TTL from 1 to 2³¹ − 1 (RFC 2181 reads a higher one as 0), a question equal to the key, RD, CD and DO equal to the key's (RFC 3225 copies DO), a response OPT exactly when the query had one, without options and with extended RCODE 0 |
| Entry length | At most 4,096 bytes; a longer answer is passed on, not stored |
| Entries | At most 1,024, so at most 4 MiB |
| Lifetime | `min(lowest TTL of the non-OPT records, 3,600 s)` from the store time |
| Full | One pass without allocation picks the victim: an expired entry first, else the least recently used one |
| Lookup | By the question key only. A record is never indexed by its own owner name, so an out-of-bailiwick record answers nothing but the question it came with (C1) |
| Negative answers | Not cached (NXDOMAIN, NODATA). Deferred; a miss costs one upstream exchange |
| Stop | `removeAll()` at `stopProxy` empties and closes the cache, so an answer still in flight is not stored after it; `startProxy` reopens it. The cache belongs to the provider object and is never written to disk |

Only a `DNSCheckedResponse` is stored. Only the exchange check and the open-query table create one, so the bytes and their parse cannot disagree, and the answer passed the ID and byte-exact question check of ADR 0032 D5 for a query this proxy sent to that resolver. A cached entry that fails its self-check on a hit is removed. A local process cannot write to the cache. It can only cause lookups, which evict other entries: a cost in speed, never in correctness.

### D4: Serve by patching the stored bytes (C4, C9)

The stored bytes are patched, never re-encoded: opaque RDATA can hold compression pointers. The parser records the offset of each non-OPT record's TTL (`DNSMessage.ttlOffsets`, internal).

| Field | Served value |
|---|---|
| ID | The query's ID |
| Question name (offset 12) | The query's name bytes. The first name of a message cannot be compressed, and the names fold equal, so the length is equal. A DNS 0x20 client gets its own case back |
| Each TTL | `min(stored TTL, 3,600) − elapsed whole seconds`. A fresh answer is served with its TTLs capped at 3,600 too (`DNSCheckedResponse.cappingTTLs()`), so no client caches an answer for longer than the proxy would |
| OPT TTL field | Unchanged: it holds the extended RCODE and flags, not a TTL |

The clock is `ContinuousClock`: it is monotonic and advances during sleep, so neither a wall-clock change nor a sleep can extend an entry (C4). An entry is a miss from the instant `now >= expiry`. Over UDP, an entry longer than the client's limit (512 bytes without OPT, else the larger of 512 and the OPT payload size) is a miss, so the proxy never sends a datagram the client did not ask for (C9).

### D5: Aliases are decided like the question (C6)

`DNSQueryDecider.decide(answer:application:)` decides the target of every CNAME record in the answer section, for the same application as the question, and returns a `DNSAnswerVerdict` (`forward` or `block`). The question is not decided again, so an audit policy records it once. The first block wins, and the client gets `DNSBlockedResponse.nxdomain(answering:)` of its query; the counters `blocked` and `aliasesBlocked` rise. An answer with more than 16 CNAME records (`DNSProxyLimits.maximumAliases`) is blocked before any rule pass (fail closed, and it bounds the rule passes per answer), as `DNSAnswerBlock.aliasLimit`, and nothing is recorded. The cap is a resource bound like the caps of ADR 0032 D5, not a rule, so it blocks under an audit policy too. DNAME is covered: a resolver sends the CNAME it synthesizes with the DNAME (RFC 6672). An audit-only policy records the alias verdicts and forwards.

### D6: One cache for all apps (C8)

The cache is shared across applications and keyed by resolver. On macOS, `mDNSResponder` already keeps one system-wide cache in front of the proxy, so a per-app partition would hide little that the system does not already show, and it would cost hit rate. The timing side channel C8 is an accepted risk in [THREAT-MODEL.md](../THREAT-MODEL.md#known-gaps).

### D7: The answer section of an A or AAAA answer fits its question (C10)

NET-020 (#32) asks that an AAAA query get its IPv6 answer. The relays need no family-specific path: `NWConnection` reaches an IPv4 or an IPv6 resolver alike, the parser holds A as 4 bytes and AAAA as 16 ([ADR 0031](0031-dns-wire-parsing.md)), and the cache key carries the type (D2). What was missing is a check that the answer holds what was asked.

For a question of type A or AAAA, the exchange check builds the chain: the question name, then the target of each CNAME record whose owner is already in it, to a fixpoint. Names compare case-folded. Each answer record must then have the question's class and be one of these:

- The asked type, with its owner in the chain.
- A CNAME, with its owner in the chain.
- A DNAME whose owner is the same as, or an ancestor of, a chain name, on label boundaries (RFC 6672). A DNAME at the root never qualifies: it would rewrite every name.
- An RRSIG whose owner is in the chain or is an accepted DNAME owner.

Any other record, or more than 16 DNAME records (`DNSProxyLimits.maximumAliases`), rejects the whole answer as `DNSExchangeRejection.unexpectedAnswer`. The authority and additional sections are not checked: the cache never looks up by their owners (C1). The RCODE is not checked, so NXDOMAIN and NODATA pass. Other question types are unchanged.

The work is bounded. The chain build is linear in the answer count. The DNAME walk hashes a suffix of a chain name only when its length equals that of a DNAME owner, and at most 16 DNAMEs are allowed, so a crafted answer cannot make the check cost much more than the parse.

The check runs in `DNSResponseIdentity.match(among:)`, after the ID and the question match, so a spoofed datagram is still counted as `idMismatch` or `questionMismatch`. One rule covers every path:

| Path | An answer that matches but does not fit |
|---|---|
| UDP exchange | Dropped and counted as `responsesDropped`, like a spoofed answer. The exchange keeps waiting for the real answer, up to 8 rejections, so one spoofed datagram cannot deny the lookup |
| TCP stream | Final, because a TCP answer cannot be spoofed off-path. The open query is removed, its budget released, and the client gets `DNSBlockedResponse.servfail(answering:)` (RCODE 2, no EDE). It does not count toward the flow's rejection limit, so the other pipelined queries go on |
| Cache hit | The self-check runs the same rule, so a stored entry is checked again on every hit. Only answers that fit are stored |

## Alternatives considered

- **A cache per application.** It closes C8. But `mDNSResponder` already shares answers across apps, the hit rate drops, and a flow without an audit token would get no cache. Rejected (cost without a real gain).
- **Re-encode answers from the parsed records.** It gives clean TTLs and IDs. But opaque RDATA (SOA, MX, SRV) can hold compression pointers that are wrong in a new message. Rejected (C9, a corrupt answer).
- **Key on the raw question bytes.** It needs no patch of the question. But a DNS 0x20 client misses on every query, and `DNSName` forbids byte keys. Rejected.
- **Wall-clock expiry (`Date`).** It is simpler to read in logs. But a clock change extends or shortens every entry. Rejected (C4).
- **Cache negative answers (RFC 2308).** It saves upstream exchanges for repeated NXDOMAIN. But it needs SOA MINIMUM parsing from opaque RDATA and its own bounds. Deferred.
- **Check aliases only on fresh answers, and store only allowed ones.** It is one check fewer per hit. But the cache is shared, and the check depends on the app and the policy in force. Rejected (C5, C6).
- **Strip the records that do not fit, and forward the rest.** The client gets an answer sooner. But stripping re-encodes the message, and opaque RDATA can hold compression pointers. Rejected (C9).
- **Answer SERVFAIL at once on a UDP answer that does not fit.** The client learns at once that the lookup failed. But one spoofed datagram would then deny a lookup that the real answer, still on its way, would serve. Rejected for UDP (C10); TCP does it, because its answer cannot be spoofed off-path.
- **Check the answer before the ID match.** It needs no candidate query. But a spoofed datagram would then be counted as the resolver's fault, and it would pay the full check. Rejected.
- **Apply D7 to every question type.** It closes C10 for MX, SRV and the rest. But each type has its own legitimate extras, which need their own tests. Deferred.
- **Serve stale answers when the resolver fails (RFC 8767).** It gives better availability. But the acceptance criterion says an expired answer goes upstream. Rejected.

## Consequences

- The consent text `dnsProxy.confirm.message`, the routing-switch footer and `PRIVACY.md` no longer say that the proxy stores nothing. They say that it keeps answers in memory for up to an hour, never writes them to disk, and clears them when it stops. An existing user sees the new text at the next activation.
- The ADR 0033 alias gap is closed for CNAME and DNAME. It stays open for the TargetName and the address hints of SVCB and HTTPS records (types 64 and 65), which the parser keeps opaque; THREAT-MODEL lists it. A name the app hard-codes, or one it resolves over DoH (NET-023), still evades a host rule.
- Existing users see the new consent text only at the next activation. No build has shipped, so no re-consent is needed.
- `WardAxisPolicy` gains `PolicySnapshotStore.decide(_:on:)`, which decides on a snapshot the caller holds and still reports audit-only verdicts.
- `DNSExchangeCheck.response(_:to:)` returns the parsed message, `DNSResponseIdentity` carries it, and `DNSOpenQueryTable` keeps each query's cache key and admitted query: one parse per response serves the match, the cache and the alias check.
- The stop summary adds `cacheHits`, `cacheStores` and `aliasesBlocked`.
- A resolver that adds unrelated records to the answer section of an A or AAAA answer is no longer usable through the proxy (D7): over UDP its answers are dropped and the client gets SERVFAIL after 5 s ([ADR 0037](0037-dns-timeout-retry.md) D3), over TCP the client gets SERVFAIL. Standard resolvers never do this. A captive portal that answers AAAA queries with A records now stalls each AAAA lookup over UDP instead of being ignored by the client. A server that sends a DNAME without its synthesized CNAME (not RFC 6672 conforming) is rejected too.
- Open items: negative caching (deferred); D7 for types other than A and AAAA (deferred); a VM step that shows a falling TTL on a repeated lookup.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `DNSAnswerCacheTests` | Test | Hit before expiry, miss at and after it (acceptance); falling TTL; ID and 0x20 case patch; the patched answer passes `DNSExchangeCheck.response`; OPT TTL untouched; LRU and expired-first eviction; 10,000 unique names keep 1,024 entries; oversize, RCODE, TC, TTL 0, OPT-option refusals; RD, CD and DO that differ from the key; 3,600 s cap; key isolation by resolver, type, RD, CD, DO and EDNS; bypass for EDNS options and ANY; UDP size limit; an out-of-bailiwick record answers nothing | D2, D3, D4 |
| `DNSMessageParsingTests`, `DNSMalformedInputTests`, `DNSParserFuzzTests` | Test | `ttlOffsets` match the wire layout; the parser stays total | D4 |
| `DNSExchangeCheckTests`, `DNSOpenQueryTableTests` | Test | The returned message; the stored key and query | D1 |
| `DNSQueryDeciderTests`, `DNSPolicyLifecycleTests` | Test | A CNAME to a denied name blocks; an allowed chain forwards; a wildcard on the target blocks; audit mode forwards and records; 17 CNAMEs block with no record, also in audit mode; an app rule without a token blocks; a decision keeps its snapshot across a saved update; a refused, reset or stopped policy answers a pending query NXDOMAIN | D1, D5 |
| `DNSAnswerPathTests` | Test | A denied question never reads the cache; a fresh answer is stored even when its alias is blocked, then served to an allowed app; a hit runs the alias check and a rule change needs no flush; a failed self-check evicts; a duplicate open TCP identity bypasses; a fresh 86,400 s answer is served with 3,600 s; no store after stop until reopen | D1, D3, D4 |
| `DNSAnswerShapeTests`, `DNSAnswerPathTests`, `DNSOpenQueryTableTests`, `DNSServerFailureResponseTests`, `DNSParserFuzzTests` | Test | The #32 acceptance case: an AAAA query gets its IPv6 answer, fresh and from the cache; A and AAAA for one name are separate entries; A in an AAAA answer, AAAA for an unrelated owner, a CNAME outside the chain, a foreign type and a DNAME that is not an ancestor are rejected; CNAME chains, case changes, DNAME, RRSIG, NODATA and NXDOMAIN pass; a CNAME loop ends; other types are unchanged; a wrong ID is still `idMismatch`; another class and 17 DNAMEs are rejected; the worst-case DNAME input stays bounded; a matched TCP answer that does not fit removes its query without a rejection count, and SERVFAIL has the expected bytes; the fuzz entry runs the check | D7 |
| `scripts/vm/run-checks.sh` | Manual | Not yet: a repeated `dig example.com` shows a lower TTL on the second answer (open item) | D4 |
