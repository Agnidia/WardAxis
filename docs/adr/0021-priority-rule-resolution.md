# ADR 0021: Priority-based rule resolution

## Status

Accepted on 2026-11-28 (NET-012, #18). Amends [ADR 0015](0015-policy-schema.md) D3.

Amended on 2026-11-28 (#19): rules are sorted once per policy in a compiled snapshot. See [ADR 0022](0022-policy-snapshots.md) D1.

Amended on 2026-11-28 (NET-014, #20): `SecurityPolicy.resolve(_:)` and `PolicyRule.applies(to:)` are internal; a flow is decided through `PolicySnapshotStore.decide(_:)`. See [ADR 0023](0023-audit-only-mode.md) D1.

## Context

Each rule criterion has an evaluator that returns a `MatchResult`, and `PolicyRule.applies(_:)` turns one result into a decision by action ([ADR 0016](0016-application-identity-matching.md) to [ADR 0020](0020-transport-port-matching.md)). Nothing joined every criterion of a rule or chose between two rules that both apply. ADR 0015 D3 fixed the direction (priority, then specificity, then rule identifier, then `defaultAction`) and left specificity to this issue.

| Constraint | Source |
|---|---|
| Precedence: explicit priority, specificity, stable rule ID, default decision | [roadmap 1.3](../../roadmap/01-network-security.md#13-policy-engine-wardaxispolicy), [ADR 0015](0015-policy-schema.md) D3 |
| Given two conflicting rules that match one flow, the higher-precedence rule decides, every time | #18 |
| Array order carries no meaning | [ADR 0015](0015-policy-schema.md) D2 |
| Unknown fields fail closed by action | [ADR 0016](0016-application-identity-matching.md) D3, [ADR 0020](0020-transport-port-matching.md) D4 |
| Bounded work per flow | [ADR 0012](0012-bounded-client-processing.md), `PolicyLimits.maximumRuleCount` (256) |

Trust boundary: TB10 (network flows and NE providers). The policy data crosses TB4.

| Threat | Example |
|---|---|
| R1: Array order decides the winner | Two components read the same rules in different orders and disagree |
| R2: An allow beats an equally ranked deny because of how the identifiers sort | `allow-a` and `deny-z` of priority 100 with the same criteria resolve to allow |
| R3: A rule that bypassed validation widens an allow | A rule built in code with priority `Int.max`, an unvalidated network or a duplicate identifier outranks every valid deny |
| R4: An unknown field earns an allow | A hidden host lets a high-priority allow apply |
| R5: Resolution costs unbounded work per flow | A sort, or a walk of every list of every rule, per flow |
| R6: A partial order makes the result depend on the scan order | Specificity that skips criteria absent from one rule is not transitive, so a linear maximum picks a different rule for a shuffled list |

## Decision

### D1: The resolution order (R1, R2)

`SecurityPolicy.resolve(_:)` takes a `PolicyFlow` and returns a `PolicyDecision` (action, and the identifier of the deciding rule or `nil`). Among the rules that apply, the winner is the first in this order:

1. The higher `priority`.
2. The more specific rule (D2).
3. A `deny` over an `allow`.
4. The lower `identifier`, compared by UTF-8 bytes.

When no rule applies, `defaultAction` decides. Step 3 is new. It replaces "lower identifier" as the first tie-breaker after specificity, so a naming convention can never turn a conflict into an allow. The order is total, and the scan is one pass, so every permutation of `rules` gives the same decision.

`PolicyRule.applies(to:)` joins the transport, port, application, network and host criteria with `MatchResult.and`, cheapest first. It then applies the joined result by action once (R4). `mode` is not read; audit mode is applied around the snapshot decision ([ADR 0023](0023-audit-only-mode.md)).

### D2: Specificity is a static tuple per rule (R5, R6)

`RuleSpecificity` is computed once in `PolicyMatch.init`. It is the same for every flow. Components compare in this order; a greater tuple is more specific:

| # | Component | Value |
|---|---|---|
| 1 | Named criteria that narrow the match | Count of `application`, its `bundleIdentifier`, `destinationHosts`, `destinationNetworks`, `transport`, `destinationPorts`. A criterion at the broadest present value of its component counts as none: hosts of rank 1, networks that cover every address (both `/0`, or an entry that bypassed validation), ports that cover all 65 535 |
| 2 | Host rank | Absent 0; an entry that bypassed validation 1; otherwise the broadest entry: a wildcard ranks `1 + labels after *.`; a list of exact names only ranks 256 |
| 3 | Network host bits (fewer wins) | Bits after the prefix of the broadest network: IPv4 `32 − p`, IPv6 `128 − p`, so `/32` and `/128` rank equal. An entry that bypassed validation counts as 128; absent 129 |
| 4 | Port count (fewer wins) | Ports covered by the ranges together: overlapping and adjacent ranges are merged, so a port counts once. An invalid range counts as 65 535; absent 65 536 |

A list is as broad as its broadest entry. An empty list bypassed validation and ranks as an invalid entry does. A criterion that excludes no flow of its kind earns no count, so adding `ports 1-65535` to a broad allow cannot outrank a narrow deny. An absent criterion takes the broadest value of its component, so every rule has a value in every component and the order is total (R6). The component order also orders rules across criteria: at equal count, a host rule outranks a network rule, and a network rule outranks a ports-only rule.

### D3: Rules that bypassed validation fail closed (R3)

| Bypass | Effect |
|---|---|
| Priority outside `0...10_000` | An `allow` never applies. A `deny` applies at the nearest bound |
| Unvalidated host, network or port entry, or an empty list | Ranks as the broadest present value of its component and earns no count (D2); matching already fails closed by action |
| More than `PolicyLimits.maximumRuleCount` rules | `resolve(_:)` denies without a scan, so the work per flow stays bounded (R5) |
| Duplicate identifiers | D1 step 3 decides between different actions; equal actions decide the same way |

## Alternatives considered

- **Specificity as the count of named criteria only.** Simple to explain. An exact host and a wildcard tie and fall to the identifier. Rejected; the roadmap's "specificity" should prefer the narrower destination.
- **Per-flow longest match.** Ranks the entry that matched this flow, as a router does. Two rules can then resolve differently for different flows, each evaluator must report which entry matched, and NET-015 explanations get harder. Rejected.
- **Identifier before action, as ADR 0015 D3 first read.** Fewer steps. An allow can beat an equally ranked deny by name (R2). Rejected.
- **Skip a component when one rule lacks its criterion.** Avoids ranking hosts over networks. The order is then not transitive, and the scan order picks the winner (R6). Rejected.
- **Sort rules once per policy.** Resolution could stop at the first rule that applies. Nothing compiles a policy yet; NET-013 snapshots can add it without changing the order. Deferred; done in [ADR 0022](0022-policy-snapshots.md) D1.

## Consequences

- Per flow, resolution is one pass over at most 256 rules with no allocation; each rule evaluates its criteria with the bounds of ADR 0016 to ADR 0020.
- `PolicySnapshotStore.decide(_:)` is the only public decision API ([ADR 0023](0023-audit-only-mode.md) D1); `PolicyRule.applies(to:)` and `SecurityPolicy.resolve(_:)` are internal. The per-criterion helpers of ADR 0016 to ADR 0020 (`applicationApplies(to:)`, `hostApplies(to:)`, `networkApplies(to:)`, `transportApplies(to:port:)`) are internal: each checks one criterion, so a provider that called one could allow a flow that another criterion of the rule rules out.
- A policy writer gets a deny on any full tie. To let an allow win, give it a higher priority or narrower criteria.
- NET-013 precompiles the order ([ADR 0022](0022-policy-snapshots.md)); NET-014 reads `mode` around the snapshot decision ([ADR 0023](0023-audit-only-mode.md)); NET-015 extends `PolicyDecision`.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `RuleResolutionTests` (`WardAxisPolicy`) | Unit tests | The #18 acceptance case in both directions and both orders; priority before specificity; each specificity component and the broadest entry of a list; IPv4 `/32` equal to IPv6 `/128`; deny over allow on a tie; byte order of identifiers; `defaultAction`; disabled rules; every criterion must apply; unknown fields for allow and deny; a known contradiction beside an unknown field; overlapping and adjacent port ranges; criteria that exclude nothing; out-of-range priorities, unvalidated entries, empty lists and duplicate identifiers; a 256-rule policy and one over the limit; the decoded fixture policy | D1, D2, D3 |
| `RuleResolutionTests` properties | Seeded property tests (SplitMix64, 4 seeds × 500 policies) | A shuffle of the rules gives the same decision; the winner has the top priority among applicable rules; an allow never wins over a deny of equal priority and criteria | D1, D2 |
