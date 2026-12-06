# ADR 0028: Live policy updates in the content filter

## Status

Accepted on 2026-12-04 (NET-004, #25). Amends [ADR 0027](0027-content-filter-provider.md) D2: the provider now reads its policy at start and on every configuration change, not only at start.

Amended on 2026-12-06 (#30): `FilterPolicyLoader` and `FilterVendorConfiguration` moved to `WardAxisPolicy` as `ProviderPolicyLoader` and `ProviderPolicyConfiguration`, read through `ProviderPolicyDocument`; the DNS proxy shares them. See [ADR 0033](0033-dns-domain-policy.md) D6.

## Context

With [ADR 0027](0027-content-filter-provider.md), the provider reads `vendorConfiguration` only in `startFilter`. A saved change reaches it only when macOS restarts it. NET-004 needs: "Given a running provider, when the configuration changes, then new flows use the new policy version".

| Constraint | Source |
|---|---|
| A running provider uses the new policy version for new flows | #25 |
| `filterConfiguration` can change during the lifetime of a filter; observe it with KVO | `NEFilterProvider.h` |
| Only a newer valid policy replaces the active snapshot; a replay or a rollback is refused | [ADR 0022](0022-policy-snapshots.md) D3 |
| An absent policy starts the audit baseline; a refused one denies every flow; a restart keeps no policy | ADR 0027 D2, F2, F3, F9 |
| No IPC, no storage and no wait on the decision path | ADR 0027 D1, F1 |

Trust boundary: TB4 (the configuration that the app saves and macOS delivers) and TB10 (flows decided while it changes).

| Threat | Example |
|---|---|
| U1: A replayed or rolled-back document takes effect | An older saved document, with fewer deny rules, comes back and replaces the running policy |
| U2: A broken update switches enforcement off without a trace | An update that the provider cannot read leaves an allow-all policy running, or nothing records the refusal |
| U3: The running provider and a restarted one disagree | A removed policy stays active until the next restart, then disappears without a log line |
| U4: An update stalls or tears the decision path | `handleNewFlow` waits while a document decodes, or sees a half-applied state |
| U5: A late change restarts a stopped filter | A KVO change that arrives after `stopFilter` installs a decider that nobody stops |
| U6: The app changes a filter that the user did not turn on | Saving a policy enables a disabled configuration, or overwrites a foreign one |

## Decision

### D1: The provider observes its configuration and applies each change (U3, U4)

`startFilter` registers a KVO observation of `filterConfiguration` before it reads the start policy. A change between the two is then applied twice, and the second time it is `unchanged`. Each change calls `FilterLifecycle.update(vendorConfiguration:)` (`WardAxisFilter`). `stopFilter`, and a failed `apply`, end the observation.

`FilterLifecycle` holds two locks. One serializes start, update and stop, and covers the decode. The other guards only the reference to the active `FlowDecider`, which `handleNewFlow` reads. A flow therefore never waits for a decode, and it sees either the old decider or the new one, never a mix.

### D2: Each change has one outcome (U1, U2, U3)

`FilterPolicyLoader.update(vendorConfiguration:into:)` applies the change to the running store:

| Change | Outcome | Logged |
|---|---|---|
| A valid document with a newer revision | Published into the running store. The identity cache and the audit buffer stay | `.private` (issuer identifier) |
| The active revision again, for example when only the enabled flag was saved | `unchanged` | Not logged |
| An older revision | `replayRefused`; the active snapshot stays (ADR 0022 D3) | Error, `.public` |
| Not `Data`, out of bounds, malformed, of a newer schema version, or invalid | `refused`; a new empty store, so every flow is denied (ADR 0027 D2) | Error, `.public` |
| No document | `resetToBaseline`; a new store on the audit baseline, as a restart would give | `.public` |

A changed document must carry a newer revision. A document with the active revision but other content is `unchanged`, as ADR 0022 D3 treats it.

A store never drops its snapshot. A reset or a refusal therefore swaps in a new `FlowDecider`, which shares the running identity resolver and audit buffer, so the drain timer (ADR 0027 D5) needs no restart. The replacement already holds the baseline, or is empty, before the swap. A store that is empty after a refusal takes any valid revision, so an issuer can recover with any valid document.

The running provider and a restarted one now reach the same policy, except for an older revision: a restart publishes it into a new store, and a running provider refuses it as a replay. A restart is the one way to roll back, and it is logged.

### D3: No update outside a running filter (U5)

`update` returns `nil` before the first start and after a stop, and changes nothing. Only `start` creates a decider. A start still builds a new resolver, so a restart keeps no identity cache (ADR 0027 F9).

### D4: The app updates only its own enabled configuration (U6)

`FilterConfigurationService.savePolicy()` saves the app's policy document only when the saved configuration is the app's own, it is enabled, and its document differs. It never enables a configuration, and it never changes a disabled or foreign one. The user already confirmed the enabled filter (ADR 0026 D3). The Network Filter tab calls it once, after its first read. Release builds have no document, so they never change a configuration that has none. A DEBUG build launched with `-WardAxisDemoFilterPolicy` saves `DemoFilterPolicy` into a running filter. Launched without it, the build removes the demo document, so the provider returns to the baseline.

## Alternatives considered

- **Keep the last-known-good snapshot on a refused update.** The Mac keeps the earlier policy, and ADR 0022 does this inside one store. Rejected: the issuer meant to replace that policy, and a provider that cannot read an update would keep enforcing stale rules without anyone noticing (U2, ADR 0027 F3). A refusal at start already denies every flow; an update behaves the same way.
- **Keep the active policy when the document is removed.** Enforcement holds. Rejected: the next restart drops it anyway, so the running and the restarted provider disagree (U3). Whoever can change the configuration can also turn the filter off, so a reset gives an attacker nothing new.
- **Restart the provider on every change.** It reuses the start path only. Rejected: the provider cannot restart itself, a restart drops the identity cache, and flows meet no decider in the gap.
- **Push updates from the app over XPC.** Rejected for now: the provider must not depend on the app running. IPC-007 (#75) delivers management updates off the decision path.
- **Accept the same revision with other content.** Rejected: a revision then names two policies, and a replay cannot be told from an edit (ADR 0022 D3).

## Consequences

- A saved change reaches a running provider at once; no restart is needed.
- A replayed document is refused while the provider runs. A restart still loads it, because the snapshot is not persisted (A2, TM2).
- An update that the provider cannot read denies every flow until a valid document arrives or the user turns filtering off ([RECOVERY.md](../RECOVERY.md)).
- Opening the Network Filter tab can save the configuration once, when its document differs.
- Open: persistence and integrity of the snapshot (A2, TM2), signed policies (#146), management delivery (IPC-007, #75), diagnostics (#27).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `FilterLifecycleTests` (`WardAxisFilter`) | Unit tests | The #25 acceptance case: a running filter on the baseline drops curl after a revision 2 update, and allows it again after revision 3; the same revision is unchanged; an older revision is refused and the active policy stays; not-data, malformed, oversize and invalid updates deny every flow, and a later valid one recovers; a removed document resets to the baseline, also after a refusal; no update before a start or after a stop; a reset keeps the audit buffer and the identity cache; a restart builds a new resolver; concurrent updates and decisions never meet "no policy"; the log lines hold no document content | D1, D2, D3 |
| `FilterPolicyLoaderTests` (`WardAxisFilter`) | Unit tests | Each `UpdateOutcome`: newer, same and older revisions; removed, not-data and malformed documents publish nothing; an absent document on the active baseline is unchanged | D2 |
| `FilterConfigurationServiceTests`, `NetworkFilterViewModelTests` (app) | Unit tests | A changed document, its removal included, is saved only into the app's own enabled configuration; never into a current, disabled, foreign or missing one; the tab saves a changed policy at load without a toggle, and a failed save shows a remedy | D4 |
| `scripts/vm/run-checks.sh`, step "Live policy update" | Manual step on the test VM | With filtering on and the provider on the baseline, relaunching WardAxis with the demo policy drops curl without a toggle, while `nc` connects and the provider PID stays the same | D1, D2, D4 |
