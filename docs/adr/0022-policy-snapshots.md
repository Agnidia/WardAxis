# ADR 0022: Immutable compiled policy snapshots

## Status

Accepted on 2026-11-28 (NET-013, #19). Completes the deferred alternative "Sort rules once per policy" of [ADR 0021](0021-priority-rule-resolution.md).

Amended on 2026-11-28 (NET-014, #20): a flow is decided only through `PolicySnapshotStore.decide(_:)`, which returns a `PolicyVerdict` with audit applied and reports audit-only verdicts; the snapshot decision is internal and `PolicySnapshotStore.resolve(_:)` is removed. See [ADR 0023](0023-audit-only-mode.md) D1, D2.

## Context

`SecurityPolicy.resolve(_:)` decides a flow from a policy value. Nothing held the active policy of an enforcement component, checked an update before it took effect, or kept the previous policy when an update was bad.

| Constraint | Source |
|---|---|
| Compile snapshots before publication and validate schema before replacement | [roadmap 1.3](../../roadmap/01-network-security.md#13-policy-engine-wardaxispolicy) |
| Given an invalid policy update, when it is published, then the previous snapshot stays active | #19 |
| `revision` grows with every change, so a consumer can refuse a replayed older policy | [ADR 0015](0015-policy-schema.md) |
| A source refusal leaves the caller on its last good policy | `PolicySourceProtocol` |
| No waiting on the synchronous decision path | [THREAT-MODEL.md](../THREAT-MODEL.md) TB10 |
| Bounded work per flow | [ADR 0012](0012-bounded-client-processing.md), [ADR 0021](0021-priority-rule-resolution.md) R5 |

Trust boundary: TB4 (policy data from the server) into TB10 (the decision path of the NE providers).

| Threat | Example |
|---|---|
| S1: An invalid policy replaces a good one | A feed delivers a policy with a duplicate rule identifier or 300 rules; the component enforces it, or enforces nothing |
| S2: A replayed older policy rolls the component back | An attacker who can deliver a captured revision 3 removes the deny rules added in revision 4 |
| S3: A flow sees a half-replaced policy | A reader gets the rules of one revision with the `defaultAction` of another |
| S4: Replacement or decision costs grow per flow | Validation or a sort runs on the decision path, or a reader waits for a publisher |

## Decision

### D1: Compile once, then decide from the compiled form (S1, S4)

`PolicySnapshot(compiling:)` is the only way to build a snapshot. It runs `SecurityPolicy.validate()` again, so a policy built in code meets the same rules as one decoded by `SchemaCodec`, including the rule-count bound and unique identifiers. A violation is thrown as `SchemaError.invalid` with its schema path.

The compiled form keeps `identifier`, `revision`, `mode` and `defaultAction`, and only the enabled rules, sorted once by the ADR 0021 D1 order. Over unique identifiers that order is total. The decision therefore needs only the first rules that apply in this order, and equals the full scan of `SecurityPolicy.resolve(_:)`. Host, network and specificity compilation stay in `PolicyMatch` (ADR 0017 D3, ADR 0018 D3, ADR 0021 D2). Audit mode and audit rules are applied around this order ([ADR 0023](0023-audit-only-mode.md) D1, D5).

### D2: One store per component, replaced atomically (S1, S3, S4)

`PolicySnapshotStore` holds an optional `PolicySnapshot` in a `Mutex`. `publish(_:)` compiles outside the lock. It then checks the revision and swaps the value in one critical section. Every refusal throws `PolicyPublishError` and leaves the active snapshot as it was. `publish(from:)` maps a `PolicySourceProtocol` refusal to `.invalid` in the same way.

A snapshot is an immutable value. `decide(_:)` takes `current` once per call and decides from that value, so a flow never sees two revisions, and a publish never changes a snapshot already read. The lock covers one copy of a reference-sized value; a reader never waits for a compile.

`PolicyPublishError` carries schema paths and revisions only, so a caller can log it with `privacy: .public`.

### D3: A revision not above the active one is refused (S2)

`publish(_:)` refuses `revision <= active.revision` as `.stale(activeRevision:offeredRevision:)`, whatever the policy `identifier`. An equal revision is refused too: two documents with one revision are an issuer error or a forgery. The issuer keeps revisions monotonic per device, also across a change of assigned policy.

### D4: No snapshot denies (S1)

Before the first valid policy, `PolicySnapshotStore.decide(_:)` returns `deny` with no rule identifier, in `enforce` mode ([ADR 0023](0023-audit-only-mode.md) D3). A missing or refused first policy is never a reason to allow.

## Alternatives considered

- **An actor for the store.** Natural Swift isolation. A Network Extension decides a flow in a synchronous callback, and an `await` there would block or reorder flows (S4). Rejected.
- **An atomic pointer swap with no lock.** Lowest read cost. Needs reference counting by hand or a third-party atomics package for an optional struct; the `Mutex` critical section is one copy. Rejected for now; revisit if profiling shows contention.
- **Compare revisions per identifier.** Lets the server assign a new policy with a lower revision. A replayed old policy under another identifier then gets in (S2). Rejected.
- **An equal revision with equal content is a no-op.** Idempotent re-delivery. Needs a content comparison and gives a forged same-revision policy a path to probe. Rejected; the caller can ignore `.stale` for a re-delivery.
- **Let each component choose its fallback with no snapshot.** Flexible. Each component would need its own fail-closed rule, and one could pick allow. Rejected (D4).
- **Persist the snapshot now.** Survives a restart. Needs the App Group container, file protection and integrity (roadmap ADR-003, ADR-011). Deferred to the snapshot-persistence work; the store accepts an `initial` snapshot for it.

## Consequences

- An enforcement component holds one `PolicySnapshotStore`, publishes each update to it and decides flows through its `decide(_:)` ([ADR 0023](0023-audit-only-mode.md) D1).
- Per flow, a decision is one lock read and at most one pass over the sorted enabled rules, with no allocation.
- A server that reuses or lowers a revision has its update refused; the device keeps the previous policy.
- NET-014 reads `mode` around the snapshot decision ([ADR 0023](0023-audit-only-mode.md)); NET-015 extends `PolicyDecision`.
- Open: persistence and integrity of snapshots on disk (A2, TM2; roadmap ADR-003, ADR-011).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `PolicySnapshotTests` (`WardAxisPolicy`) | Unit tests | The #19 acceptance case for a policy built in code and for refused source fixtures; compile refusals (rule limit, duplicate identifiers, empty match, priority, network, empty list, revision 0) with their schema path; disabled rules left out; sorted order; equal decisions to the decoded fixture policy | D1, D2 |
| `PolicySnapshotTests` replay | Unit tests | Lower and equal revisions refused, also under another identifier; a newer revision replaces | D3 |
| `PolicySnapshotTests` empty store | Unit tests | Deny with no rule identifier before the first publish; an initial snapshot decides | D4 |
| `PolicySnapshotTests` concurrency | Seeded concurrency tests (3 seeds) | 64 publishers in shuffled order and 8 readers: every read is one whole revision, revisions never go back for a reader, the store ends on the newest | D2, D3 |
| `RuleResolutionTests` properties | Seeded property tests (4 seeds × 500 policies) | The snapshot decision equals the full-scan decision | D1 |
