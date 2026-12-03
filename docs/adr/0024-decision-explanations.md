# ADR 0024: Decision explanations

## Status

Accepted on 2026-11-29 (NET-015, #21). Amends [ADR 0011](0011-versioned-schemas.md) (the `flowDecision` event body) and completes the open items of [ADR 0023](0023-audit-only-mode.md) D2 (the event and the buffer behind `onAuditOnly`).

## Context

A verdict named the deciding rule, the policy and its revision ([ADR 0023](0023-audit-only-mode.md) D2), but not why that rule decided. A `flowDecision` event carried only an action and a rule identifier: no policy, no revision, no reason. Nothing showed a decision to the user.

| Constraint | Source |
|---|---|
| Each decision carries the matched rule, policy version and reason; shown in UI and logs | #21, [roadmap 1.3](../../roadmap/01-network-security.md#13-policy-engine-wardaxispolicy) |
| Given a denied flow, when its event is read, then the matched rule ID and reason are present | #21 |
| Explanations report a fail-closed `unknown` result | [ADR 0016](0016-application-identity-matching.md) Consequences |
| No event field holds matched content or free text | `SecurityEvent`, [AGENTS.md](../../AGENTS.md) |
| No allocation, blocking or I/O on the synchronous decision path | [THREAT-MODEL.md](../THREAT-MODEL.md) TB10, [ADR 0021](0021-priority-rule-resolution.md) R5 |
| The report closure hands off to a bounded buffer | [ADR 0023](0023-audit-only-mode.md) D2 |
| A synthetic result is never presented as a shipped-build result | `EventProvenance` |
| Version 1 may be redefined before release | [ADR 0015](0015-policy-schema.md) D5 |

Trust boundary: TB10 (the decision path) into the events that the app and the logs read.

| Threat | Example |
|---|---|
| E1: An explanation leaks flow content | A reason string interpolates the host name or the URL into a log line |
| E2: An event credits the wrong source | An event names a rule with reason `defaultAction`, a policy with reason `noActivePolicy`, an allow with reason `ruleUnknownField`, an enforced part under a recorded default or naming the recorded rule, or a deny the component never applied |
| E3: A fail-closed deny looks like a match | A deny applied by an unknown application reads as "matched rule", and the operator cannot see the platform gap |
| E4: The report buffer stalls or grows | A flood of audit hits allocates per hit, a drain holds the lock while it copies, or a caller sizes the buffer past memory |
| E5: A flood hides the newest audit hits | A full buffer refuses new entries, so the latest trial-rule hits are lost silently |
| E6: A synthetic decision passes as real | The demo decisions of a DEBUG build show as a device's live results |
| E7: An audit rule hides the decision that applied | A trial rule wins the recorded decision, and the event never names the rule or default that set the applied action |
| E8: A source buries real decisions | Future-dated events hold the top of the list, or a replayed identifier returns once its original scrolled out |

## Decision

### D1: A closed reason set (E1, E3)

`DecisionReason` (`WardAxisCore`) has four cases: `ruleMatched`, `ruleUnknownField` (a deny rule applied because a field it names was unknown, ADR 0016 D3), `defaultAction` and `noActivePolicy`. `PolicyRule.application(to:)` returns the reason, or `nil` when the rule does not apply, from the single place where a criterion result becomes a decision. `PolicyDecision` carries it. The resolution order and the one-pass scan do not change.

A closed set keeps free text out of events. Each reader renders the same reason, and a localized UI string exists for each case.

### D2: The event carries the explanation (E2, E7)

`FlowSummary.decision` is a required `DecisionExplanation`: the recorded action, the reason, the rule identifier, the `PolicyReference`, the policy `mode`, an `audit` flag and an optional `enforced` part. `PolicyMode` moves to `WardAxisCore` beside `PolicyAction`, as events now report it. `FlowSummary.action` stays the applied action. `audit` is set when audit changed the outcome: the recorded or the enforced action is not the applied one. `enforced` (`EnforcedDecision`: action, reason, rule identifier) is present if and only if the decision of the rules not in audit differs from the recorded one, so when an audit rule wins, the event still names the rule or default that set the applied action. `PolicyVerdict.explanation` and `PolicyVerdict.flowSummary(remoteHost:remotePort:transport:)` build them from a verdict; the provider supplies the flow fields, as a verdict holds none.

Validation refuses an explanation that credits the wrong source, at a schema path:

| Rule | Refusal |
|---|---|
| A rule reason names a rule; other reasons name none | `ruleIdentifier` `missingRequired` or `contradictory` |
| `noActivePolicy` names no policy; every other reason names one | `policy` `contradictory` or `missingRequired` |
| `noActivePolicy` is a deny and never audit (ADR 0023 D3) | `action` or `audit` `contradictory` |
| `ruleUnknownField` is a deny: an unknown field lets only a deny rule apply (ADR 0016 D3) | `action` `contradictory` |
| Without `audit`, the recorded and the enforced action are the applied action | `action` or `enforced.action` `contradictory` |
| With `audit`, the recorded or the enforced action differs from the applied one | `audit` `contradictory` |
| The applied action is the enforced one in `enforce` mode and `allow` in `audit` mode (ADR 0023 D1) | `mode` `contradictory` |
| `noActivePolicy` is in `enforce` mode | `mode` `contradictory` |
| `enforced` differs from the recorded decision, is never `noActivePolicy`, is absent under `noActivePolicy` and `defaultAction` (no rule applied, so none was enforced), never names the recorded rule (a rule is in audit or not), and follows the rule-identifier and `ruleUnknownField` rules above | `enforced` `contradictory`, or the field inside it |
| A reason outside the set, an extra field | `wrongShape`, `unknownField` at decode |

Version 1 of the event is redefined in place (ADR 0015 D5).

### D3: The log line holds identifiers and enum values only (E1)

`DecisionExplanation.logDescription(appliedAction:)` writes fixed keys, enum raw values, the rule identifier, the policy identifier and the revision. Identifiers pass `FieldRules.isIdentifier`: issuer-defined, ASCII, bounded, never flow content. The host, address, port and application stay out of it. An identifier is still chosen by the policy issuer and may name a person or a site, so the line is logged as `.private`, as AGENTS.md requires for every message that is not a fixed string. Warnings about dropped events are fixed strings; their counts go to a separate `.private` line.

### D4: A fixed ring buffer behind `onAuditOnly` (E4, E5)

`AuditVerdictBuffer` holds `PolicyLimits.auditBufferCapacity` (256) verdicts. Its storage is allocated in `init`, twice: the live slots and a cleared spare. The capacity is clamped to `1...PolicyLimits.auditBufferMaximumCapacity` (4096), so a caller cannot make that allocation trap. `append(_:)` takes one `Mutex`, writes one slot and returns, with no allocation and no I/O. A full buffer overwrites the oldest verdict and counts it in `dropped`. `drain()` returns the verdicts oldest first with the count, and resets both. Under the append lock it only swaps the live and spare storage and resets the counters; it copies the verdicts out and releases them after the lock is released, then returns the cleared storage as the next spare. A second lock serializes drains, so each finds the spare in place. The wiring is `PolicySnapshotStore(onAuditOnly: buffer.append)`.

### D5: A decision list in the app, synthetic data labeled (E6, E8)

The app shows the recent decisions on a Decisions tab, and the newest one on Home: applied action, destination, reason, rule, policy and revision, the enforced decision when an audit rule changed it, an Audit badge, and a Synthetic or Lab badge that names the origin of each non-`live` event. `DecisionEventService` reads an event source, cuts a batch to its newest `SchemaLimits.maximumBatchSize` events, drops each event that is not a valid `flowDecision`, and logs each explanation (D3). A source hands out each event once, so the service keeps a window of the `SchemaLimits.maximumBatchSize` most recently read decisions across reads: a refresh adds to the list, and the memory held stays bounded. The window is ordered by arrival, newest first, and so is each batch: a source delivers oldest first, so the service reverses the batch and never sorts by `occurredAt`. The source sets that time, so a future date would otherwise hold the top of the list and Home's last decision. The service remembers the last ten windows' identifiers in a fixed ring apart from the window, so a replay is refused even after its original scrolled out, and only fresh events are logged. When loads overlap, only the latest one sets the screen's state.

No provider delivers events yet, so the Release build has no source and shows the empty state. A DEBUG build uses `DemoDecisionEventSource`: a demo policy run through a real `PolicySnapshotStore` on documentation hosts and addresses, so every explanation is one the engine built. Its events are `synthetic`. `WardAxisCoreSynthetic` stays out of the app. The app target links `WardAxisCore` for the event types and `WardAxisPolicy` for the DEBUG demo engine. A Release build references nothing in `WardAxisPolicy`; the package links statically and the linker dead-strips unreferenced code, so it ships no policy engine until a Release caller needs one (NET-016+).

## Alternatives considered

- **A free-text reason.** Easy to read in a log. It lets flow content into an event and every reader renders it differently (E1). Rejected.
- **A per-criterion trace (which field matched which entry).** The most detail. Unbounded per flow, it names the matched host or network entry, and ADR 0021 rejected per-flow match reporting. Rejected (E1, E4).
- **Only `ruleMatched`, with the unknown case folded in.** One fewer case. The platform gap of ADR 0016 stays invisible (E3). Rejected.
- **Put the explanation on `SecurityEvent.policy`.** Reuses a field. `policy` means "a component started to enforce" and is refused on a `flowDecision`; the reason and the rule would still need a home. Rejected.
- **A buffer that drops the newest verdict, or blocks when full.** Dropping the newest hides the latest trial-rule hits (E5); blocking stalls the provider (E4). Rejected.
- **Log the explanation as `.public`.** Readable in a sysdiagnose. Issuer-chosen identifiers would reach the unified log in clear text, against the AGENTS.md log rule. Rejected.
- **Show demo data in the Release build.** Fills the screen before providers exist. A user would read synthetic data as device results (E6). Rejected.

## Consequences

- Every `flowDecision` event and fixture carries `decision`. A provider (NET-016+) builds its events with `verdict.flowSummary(...)` and drains an `AuditVerdictBuffer` off the decision path.
- The policy decision path still makes one pass with no allocation; a reason adds one enum value per decision.
- The Decisions screen reads a real source once providers write events to the App Group (NET-016+).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `DecisionExplanationTests` (`WardAxisPolicy`) | Unit tests | The #21 acceptance case: a denied flow's event, encoded and decoded, names the rule, `ruleMatched` and the policy revision; each reason; the revision fixed after a newer publish; audit policy and audit rule, each naming the enforced rule or default; the log line has the expected keys and no host, address or port | D1, D2, D3 |
| `RuleResolutionTests` properties | Seeded property tests | A rule reason if and only if a rule identifier; the winner's own reason; snapshot and full scan agree on the reason; every verdict, enforce or audit, with either default, builds an event that validates, with an enforced part exactly when the enforced decision differs | D1, D2 |
| `SchemaFixtureTests` (`WardAxisCore`) | Fixture tests | The `decision` object decodes and round-trips; missing decision, unknown reason, extra field, rule without identifier, default with rule, rule without policy, no policy with reference, audit without policy, action mismatch, an allow with `ruleUnknownField`, a forged audit flag, an enforced part equal to the recorded one or disagreeing with the applied action, an enforce-mode deny reported as allowed, `noActivePolicy` in audit mode, each at its path; an audit-rule event and an audit-policy event round-trip | D2 |
| `AuditVerdictBufferTests` | Unit tests | Order, drop-oldest with count, wrap after a drain, repeated drains across swapped storage, capacity floor and ceiling, default capacity, 16 concurrent writers lose no count, drains racing appends lose and duplicate nothing, store wiring holds exactly the audit-only verdicts | D4 |
| `DecisionEventServiceTests`, `DecisionsViewModelTests` (app) | Unit tests | No source, a failing source, newest first, invalid, forged and non-flow events dropped, oversize batch cut to its newest events, a later read adds to the shown decisions, a replayed identifier rewrites nothing, also after it scrolled out, future-dated events cannot hold the top, the window and the remembered identifiers stay bounded, a failed read keeps the shown decisions, demo events cover every reason and are synthetic; rows carry rule, policy, reason and provenance, a refresh keeps the shown rows, an earlier overlapping load never overwrites the latest, IPv6 destinations | D5 |
| `LocalizationCoverageTests` | Unit test | Every reason and label is translated in every shipped language | D1, D5 |
