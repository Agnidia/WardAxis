# ADR 0023: Audit-only mode for policies and rules

## Status

Accepted on 2026-11-28 (NET-014, #20). Amends [ADR 0015](0015-policy-schema.md) D2 (a required rule field `audit`) and [ADR 0022](0022-policy-snapshots.md) D1, D2 (the store is the only decision path).

## Context

`SecurityPolicy.mode` (`enforce`, `audit`) is required since [ADR 0015](0015-policy-schema.md). Nothing read it: `PolicySnapshot.resolve(_:)` and `PolicySnapshotStore.resolve(_:)` returned the policy decision, and a provider applied it in both modes ([ADR 0022](0022-policy-snapshots.md) D1). A rule could not be tried inside an enforcing policy.

| Constraint | Source |
|---|---|
| Given audit mode, when a deny rule matches, then the flow is allowed and the deny decision is recorded | #20 |
| Mode flag in the snapshot; audit decisions are observable | #20, [roadmap 1.3](../../roadmap/01-network-security.md#13-policy-engine-wardaxispolicy) |
| Start in audit mode and validate removal before enforcement | [roadmap 1](../../roadmap/01-network-security.md) |
| A required field has no default, so a reader never guesses | [ADR 0015](0015-policy-schema.md) D2 and its rejected alternatives |
| No snapshot denies | [ADR 0022](0022-policy-snapshots.md) D4 |
| No waiting on the synchronous decision path | [THREAT-MODEL.md](../THREAT-MODEL.md) TB10, [ADR 0021](0021-priority-rule-resolution.md) R5 |
| Never log matched content | [AGENTS.md](../../AGENTS.md) |

Trust boundary: TB4 (policy data from the server) into TB10 (the decision path of the NE providers).

| Threat | Example |
|---|---|
| A1: A provider enforces a decision that audit only records | A component applies the raw decision and drops every denied flow during an audit rollout, so the rollout breaks the device it was meant to observe |
| A2: An audit-only decision is not observable | Audit allows the flow and keeps no trace of the deny, so the operator learns what enforcement blocks only after enforcement starts |
| A3: Audit applies without a valid policy | A component with no snapshot, or with a refused update, treats the missing policy as audit and allows every flow |
| A4: A policy deliverer switches enforcement off | An attacker replays an older audit revision, or sends an invalid one or one with no `audit` flag, to stop enforcement |
| A5: Recording a verdict records flow content | The reported value carries the host name or address of the flow into a log |
| A6: An audit rule changes enforcement | A trial `allow` rule at priority 10 000 outranks an enforced deny and opens the flow; a trial deny hides the enforced rule below it |
| A7: The report stalls the decision path | The report callback writes to disk, or calls back into the store under its lock and deadlocks |

## Decision

### D1: The store is the only decision path, and it returns a verdict (A1)

`PolicySnapshotStore.decide(_:)` returns a `PolicyVerdict`. `PolicySnapshot.decide(_:)`, `PolicySnapshot.resolve(_:)`, `SecurityPolicy.resolve(_:)` and `PolicyRule.applies(to:)` are internal, and `PolicySnapshotStore.resolve(_:)` is removed. A provider therefore gets no decision without the mode applied and the report made (D2). `current` stays public for inspection of `revision` and `mode`.

`appliedAction` is the action the component applies: `allow` in an `audit` policy, otherwise the enforced decision (D5). An audit policy allows every flow, so a rollout in audit cannot block traffic.

### D2: The decision is recorded whole, and the store reports audit-only verdicts (A2, A5, A7)

`verdict.decision` is the ADR 0021 decision over every enabled rule, audit rules included: the action and the deciding rule identifier, or `nil` for `defaultAction`. A deny rule applied by an unknown field is recorded too (ADR 0016 D3). An audit policy changes only `appliedAction`, never how the policy decides, so it records what the same policy enforces.

`isAuditOnly` is true when `decision.action` or `enforcedDecision.action` differs from `appliedAction`: audit let a deny through, or an audit rule would change the outcome. Both are compared: in an audit policy, a trial allow can win `decision` while the enforce-mode decision is a deny, and that deny must still be reported. For each such verdict, `decide(_:)` calls the `onAuditOnly` closure given to the store's initializer. The closure runs synchronously, after the lock is released, so it can read the store. Its contract: no blocking and no I/O, only a hand-off to a bounded buffer. NET-015 defines the event the buffer turns into.

The verdict also names the `policyIdentifier` and `revision` of the snapshot that decided, fixed when it is built. A report made after a newer publish therefore names its own policy, and a no-snapshot deny (both `nil`) is told apart from a deny by `defaultAction`.

A verdict holds two decisions, a mode, a policy identifier and a revision: actions, identifiers and no flow field. Reporting it does not report the host, address, port or application of the flow.

### D3: Audit needs a valid snapshot (A3, A4)

With no snapshot, `decide(_:)` returns a deny in `enforce` mode and reports nothing (ADR 0022 D4). A verdict's initializer is internal, so every verdict comes from a validated snapshot or from this deny.

The mode and the `audit` flags reach a component only through `publish(_:)`, with the same checks as every other field. A policy that fails validation, a missing or unknown `mode`, a missing or non-boolean `audit` (refused at decode, D4), and a revision not above the active one (ADR 0022 D3) are refused. The previous snapshot stays active, with its mode and flags.

### D4: `audit` is a required rule field (A4, A6)

Every rule carries `audit: true` or `audit: false`, like `enabled`. There is no default: an issuer that omits the flag has its policy refused, so no reader decides whether the rule was meant to enforce. An audit rule is validated like every other rule, also when disabled. Version 1 is redefined, as ADR 0015 D5 allows before release.

### D5: An audit rule never changes enforcement (A6)

The snapshot keeps the ADR 0021 order; `audit` does not change a rule's rank. One pass over the sorted enabled rules finds two winners: the first rule that applies (`decision`) and the first rule not in audit that applies (`enforcedDecision`). The pass stops at the second, so it stays one bounded pass. With no such rule, `defaultAction` decides.

`enforcedDecision` is therefore the decision of the same policy with its audit rules removed. A trial allow cannot open a flow, and a trial deny cannot hide the enforced rule below it.

## Alternatives considered

- **Return the decision and let each provider read `mode`.** Smallest change. Each provider then needs its own audit rule, and one that forgets it enforces in audit mode (A1). Rejected.
- **Keep a public decision on `PolicySnapshot`.** Lets a provider decide several times from one held snapshot. That path skips the report (A2). Rejected; `decide(_:)` reads `current` once per call.
- **Override the decision to `allow` in audit mode.** One field to read. The deny and its rule are lost (A2). Rejected.
- **A flag on the verdict only, recorded by the caller.** No callback on the decision path. Each provider must remember to record it (A2). Rejected in favor of the store report, with the D2 contract against A7.
- **A bounded ring buffer or per-rule counters in the store.** No caller code. Adds state, a second lock and a buffer policy to the store before NET-015 defines the event. Deferred to NET-015.
- **Audit mode with no snapshot.** Lets a fresh install allow traffic before the first policy. A missing or refused policy would then switch enforcement off (A3). Rejected.
- **An optional `audit` flag that defaults to `false`.** Shorter documents, and the default is the stricter value. ADR 0015 rejected defaults for rule fields (T1); one rule for every field is easier to review. Rejected.
- **An audit rule applies its action as `allow`.** Simpler: the policy-mode rule per rule. A trial allow at a high priority would then open flows (A6), and a trial deny would allow flows that a lower enforced deny blocks. Rejected (D5).

## Consequences

- A provider creates one `PolicySnapshotStore` with an `onAuditOnly` closure, decides every flow through `decide(_:)` and applies `appliedAction`.
- Every policy document names `audit` on every rule. The fixtures and the configuration feed test documents carry it.
- Audit gives the policy issuer no new power: a policy that allows everything was already possible. The authenticity of the policy is TB4 work (signed policy, roadmap ADR-011, phase 5).
- NET-015 extends `PolicyDecision` with the explanation and defines the event and the buffer behind `onAuditOnly` ([ADR 0024](0024-decision-explanations.md) D1, D2, D4).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `AuditModeTests` audit policy (`WardAxisPolicy`) | Unit tests | The #20 case: a matching deny rule in an audit policy allows the flow and records the deny with its rule; a deny by `defaultAction`; an allow is not audit-only; enforce mode applies the decision; the audit fixture records what the same policy enforces; an unknown field records the fail-closed deny | D1, D2 |
| `AuditModeTests` audit rules | Unit tests | A trial deny records the deny and enforcement falls to the next rule; a trial allow at the top priority never opens a denied flow; a losing trial rule; equal actions not audit-only; a disabled audit rule; an invalid audit rule refused; the decoded audit-rule fixture | D4, D5 |
| `AuditModeTests` reporting | Unit tests | Exactly the audit-only verdicts are reported; an audit policy reports its denies, also one hidden by a trial allow and an enforced deny below a trial deny; the verdict names its policy and revision, also when a newer policy is published before the report is read; the report runs outside the lock; no snapshot reports nothing and has no revision | D2 |
| `AuditModeTests` abuse paths | Unit tests | No snapshot enforces a deny; a replayed older audit revision, an invalid audit update and a source update with an unknown or missing mode or a missing or string `audit` keep enforcement on | D3, D4 |
| `PolicyFixtureTests` | Unit tests | `audit` decodes and round-trips; missing and string `audit` refused at `$.body.rules[0].audit` | D4 |
| `RuleResolutionTests` properties | Seeded property tests (4 seeds × 500 policies, random `audit`) | `enforcedDecision` equals the full-scan decision of the policy without its audit rules | D5 |
| `PolicyVerdict` type | Review | Fields are two decisions, a mode, a policy identifier and a revision only | D2 |
