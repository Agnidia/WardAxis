# ADR 0037: DNS timeout and retry

## Status

Accepted on 2026-12-08 (NET-022, #34).

## Context

The DNS proxy of [ADR 0032](0032-dns-proxy-lifecycle.md) gives each query one try under a 5 s deadline (D5), and [ADR 0036](0036-upstream-resolver-configuration.md) D3 sends it to the first configured resolver only, leaving the rest of the list to NET-022. On UDP a timeout is a silent drop, so the app waits on its own resolver timers, and a dead first resolver stalls every lookup on the Mac. The acceptance criterion of NET-022 is: *given an unresponsive upstream, when a query is made, then it fails within the timeout*.

| Constraint | Source |
|---|---|
| A query and its resolver come from one policy snapshot | ADR 0036 D1 |
| No fallback to the resolver the app addressed once the policy names one | ADR 0036 D3 (U4) |
| A TCP flow is pinned to the choice of its first forwarded query; a policy update never moves it | ADR 0036 D3 |
| The cache keys on the resolver asked, so a hostile resolver fills only its own key space | [ADR 0035](0035-dns-answer-cache.md) D2, ADR 0036 D4 |
| Every bound is a fixed cap, and every wait ends at a deadline | ADR 0032 D5 |
| `WardAxisDNS` stays portable to Linux and Windows | [ADR 0034](0034-cross-platform-readiness.md) |

Trust boundary: TB10 (network flows and NE providers). See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| R1: A dead resolver stalls every lookup | The first configured resolver drops all packets, and every app on the Mac waits its own timeout per lookup |
| R2: Retries amplify traffic | A process floods the proxy with queries for a name the resolver never answers, and each query turns into many upstream packets |
| R3: A retry escapes the policy | The configured resolver does not answer, and a retry goes to the resolver the app addressed or to any address outside the policy's list |
| R4: A failover answer poisons another resolver's cache entries | An answer from the second resolver is stored under the key of the first and served later to queries that go to the first |
| R5: An open-ended wait | A retry loop resets its timer on each try, so a lookup never ends |

## Decision

### D1: At most 3 tries, 2 s each, 5 s in all (R1, R2, R5)

| Bound | Value | Constant |
|---|---|---|
| Tries per query | 3 | `DNSProxyLimits.maximumAttempts` |
| One try | 2 s | `DNSProxyLimits.attemptTimeout` |
| All tries together | 5 s | `DNSProxyLimits.exchangeTimeout` |

Tries run one after another, never in parallel. Each try uses a new upstream connection, so a UDP retry also has a new source port. A try ends at its own deadline, and the total deadline ends the whole query, however many tries are left: with one silent resolver the tries take 2 s, 2 s and the last 1 s, and the app gets its answer at 5 s. `withRetries` in `WardAxisDNS` holds this rule, on top of `withDeadline` (ADR 0032 D5), so `swift test` covers it. A try fails on a timeout, a connection failure or the rejected-answer limit. A cancelled query is not retried.

A resolver's answer is final: a matched SERVFAIL or REFUSED is passed to the app and not retried. A retry on such answers would add load for a name the resolver has already given up on (R2).

### D2: Failover only along the policy's list (R1, R3)

`DNSUpstreamChoice.configured` now holds the whole `dnsResolvers` list of the snapshot, in order. The tries walk the list and wrap around: one resolver is tried 3 times, `[a, b]` as `a, b, a`, and a list of 3 as `a, b, c`. `PolicyLimits.maximumDNSResolvers` is 3, the number of tries, so every resolver a policy lists can be tried and no entry is accepted but never used (ADR 0036 amended). With no configured resolver (`addressed`), the app's own resolver is retried on itself. A configured entry that cannot become an endpoint is skipped. When no entry can, the query is dropped (`upstreamUnusable`), as in ADR 0036 D3. No try ever goes to the resolver the app addressed while the policy names others, and an audit policy's list is still not applied ([ADR 0023](0023-audit-only-mode.md)). Before each try after the first, `withRetries` asks `mayRetry`, which the relays answer with `decision.isCurrent`: once a policy update replaces the snapshot that chose the list, the query makes no further try to that list. Its answer would become NXDOMAIN anyway (ADR 0035 D1), so a further try would only contact resolvers that the policy now in force may not name.

A TCP flow retries only its connection: it tries the list in the same order until one connection is ready, and pins the flow to that connection. A query on an open stream is not sent again. TCP delivers it or the connection fails, and the open-query timeout ends the flow. The pin keeps the whole choice, so `canShare` still compares the list.

### D3: SERVFAIL when the tries end (R1)

When every try failed or the 5 s passed, the UDP relay answers the app with SERVFAIL (`DNSBlockedResponse.servfail`), so the app's lookup fails within the proxy's bound instead of its own timers. A TCP flow writes SERVFAIL for each open query through its one write gate before it closes on a query timeout. A query's 5 s run from its arrival, the time spent connecting included, and the flow checks its deadlines once a second, so on TCP the SERVFAIL comes at most a second after the 5 s. When no resolver of the list accepts the flow's connection, the query that asked for it gets SERVFAIL and the flow closes as before; later queries in the same read are lost with the flow, and the client reconnects. A query cancelled because its flow closed gets no answer. The counters `timeouts` and `upstreamFailures` count as before, and `retries` counts each try after the first.

### D4: The cache stores only answers from the keyed resolver (R4)

`DNSAnswerPath.complete` takes the resolver that answered (`answeredBy`) and stores only when it is the key's resolver, so the rule lives in the package and has a test, not in each relay. An answer is stored only under the key of the resolver that gave it. On UDP the key is built before the forward, for the first endpoint of the list, so an answer that a later resolver gave is passed to the app but not stored, and the next query tries the first resolver again. A TCP flow pinned to a later resolver keys its later queries on that resolver, which answers all of them, so their answers are stored under its own key.

### D5: No hedging (R2)

On UDP an admitted query costs at most 3 upstream packets, sent one after another. The global in-flight budget of ADR 0032 D5 holds one slot for the whole exchange, tries included, so retries cannot raise the number of exchanges in flight.

On TCP the connection tries run before the query takes a budget slot. They are bounded by the 512-flow cap instead: at most 3 connection attempts per flow, one after another, each with the kernel's SYN retransmissions, and none once the flow is pinned.

## Alternatives considered

- **Hedged queries: send to two resolvers at once and take the first answer.** Faster when the first resolver is slow. Rejected (R2): it doubles upstream traffic for every query, not only for failures.
- **Keep the silent drop.** No reply is the least behaviour change. Rejected (R1): the app then waits on its own timers, several seconds per try, and fails well after the proxy's bound.
- **Retry on SERVFAIL or REFUSED answers.** Some resolvers return SERVFAIL for a transient upstream fault. Rejected (R2): the resolver has answered, and a retry adds load for a name it has given up on.
- **Fall back to the resolver the app addressed when the list fails.** Lookups would keep working. Rejected (R3): it bypasses the policy, as ADR 0036 U4 states.
- **A retry budget per flow or per process.** It bounds a noisy client more tightly. Rejected for now: the per-flow and global in-flight caps of ADR 0032 D5 already bound concurrency, and D1 bounds the packets per query.
- **Remember which resolver is healthy and skip it for a while.** Later queries would not pay the 2 s for a dead first resolver. Rejected: an attacker on the path, or one who forges answers, could steer the memory and so the traffic of every app, and the state would outlive the policy snapshot that chose the list.
- **Keep earlier tries listening after the next one starts.** A late answer to try 1 would still be used. Rejected: tries would then overlap, which is hedging in another form (R2), and each try would hold a socket for the whole 5 s. A late answer to an earlier try is thrown away.
- **Resend on an open TCP stream.** It would avoid a reconnect. Rejected: TCP is reliable, and a resend on the same connection only duplicates a query the resolver already has.

## Consequences

- A dead first resolver costs at most 2 s per lookup while a later one answers. With no answer at all, the app gets SERVFAIL within 5 s.
- On UDP, answers from a failover resolver are not cached until the first resolver answers again, so failover lookups always go upstream. A TCP flow pinned to a later resolver caches that resolver's answers under its own key.
- The tries and the SERVFAIL also apply when no resolver is configured (the app's own is retried on itself) and under an audit policy. ADR 0023 still holds: audit never changes which resolver gets a query, and SERVFAIL only replaces a silence the app would have timed out on.
- The failover order is also the order in which names are disclosed. An attacker on the path who drops packets to the first resolver moves the names to the second, which the policy names too, so no name leaves the set the policy chose.
- A query whose policy is replaced during its tries ends with the error of its last try and gets SERVFAIL.
- The DNS proxy's stop line gains the `retries` counter.
- DoH and DoT (NET-023) inherit the same schedule, applied to their connections.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `DNSRetryTests` (`WardAxisDNS`) | Test | Schedule order for 0, 1, 2, 3 and 4 endpoints; the first success returns its endpoint; a timeout or an error moves to the next try; at most 3 tries; the total deadline ends a hanging operation; cancellation is not retried; a refused `mayRetry` starts no further try | D1, D2, D5 |
| `DNSUpstreamChoiceTests` (`WardAxisDNSPolicy`) | Test | The decision carries the full list in order; unusable entries are skipped; no usable entry gives no endpoint and never the addressed one; `none` gives none; an audit policy's list is not applied; `canShare` compares lists; the resolver cap is at most the try count | D2 |
| `run-checks.sh`, the failover and unreachable resolver step ("test on vm", `-WardAxisDemoFailoverResolver`, `-WardAxisDemoUnreachableResolver`) | Manual | With `[192.0.2.1, 1.1.1.1]` lookups answer within 5 s through Cloudflare; with `[192.0.2.1]` alone `dig` gets SERVFAIL within 5 s over UDP and TCP; the provider keeps its PID; the stop line shows retries | D1, D2, D3 |
| `DNSAnswerPathTests` (`WardAxisDNSPolicy`) | Test | An answer from another resolver than the key's is served and not stored; one from the key's resolver is stored | D4 |
