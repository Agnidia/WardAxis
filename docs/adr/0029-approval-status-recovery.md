# ADR 0029: Approval status and recovery steps

## Status

Accepted on 2026-12-05 (NET-005, #26). Builds on [ADR 0025](0025-system-extension-lifecycle.md) D5; replaces its static approval guidance.

Amended on 2026-12-10 (NET-025, #37): D4 is not done through `ApprovalState`. The URL filter (NET-024) and the packet tunnel (NET-025) report a declined configuration prompt as a `permissionDenied` error of their own service, with a recovery step in their tab. See [ADR 0040](0040-packet-tunnel-dns-filter.md) D7.

Amended on 2026-12-16 (#38): the consent screen precedes the approval state, which stays on the tab. See [ADR 0041](0041-consent-activation.md) D3.

## Context

[ADR 0025](0025-system-extension-lifecycle.md) shows the install state, the request status and one static guidance text. NET-005 needs: "Given the user denies approval, when the app opens, then the status and recovery steps are shown".

| Constraint | Source |
|---|---|
| An approval state model and user guidance for a denial | #26, [roadmap 1.1](../../roadmap/01-network-security.md#11-network-extension-infrastructure) |
| A direct link to System Settings and the recovery steps | ADR 0025 Consequences |
| Only the user, with an administrator password, allows a system extension | `OSSystemExtensionManager`, ADR 0025 D1 |
| The app runs in the App Sandbox | ADR 0008 |
| Error messages do not expose system internals | ADR 0025 D5, [AGENTS.md](../../AGENTS.md) |
| iOS and tvOS have no network extension yet | NET-024, NET-025 |

Trust boundary: TB2 ([THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries)), at the host app and `sysextd`, and the host app and System Settings.

| Threat | Example |
|---|---|
| P1: The app approves the extension for the user | A recovery button toggles the extension switch, or a UI script approves it through the app |
| P2: The link opens something other than the approval pane | An undocumented `x-apple.systempreferences:` URL lands on a different pane after a macOS update, and the user follows wrong steps |
| P3: An unknown state reads as approved | A failed state query leaves the screen at **Approved**, and the user thinks the filter runs |
| P4: A stale answer shows a wrong state | A replaced request fails late, and the screen shows a denial while the extension is enabled |
| P5: A step leaks internals | A step prints an OS error name or description |

## Decision

### D1: One approval state, derived from what the OS reports (P3, P4)

`NetworkFilterViewModel.ApprovalState` has seven cases: unknown, not requested, awaiting approval, denied, blocked by policy, approved and pending restart. It is computed from the polled install state and the request status only; the view model stores no approval value of its own. A failed state query gives **unknown**, never **approved**. A switch turned off in System Settings reads as **denied**. The first match wins, in this order: blocked by policy, pending restart, awaiting approval, denied, approved, not requested, unknown. A policy block outranks all, because no step in System Settings overrides it, but only while the OS does not report the extension enabled: the refusal stays in the request status until the next request, and an MDM change can lift the block without one; a pending restart outranks approval, because approving no longer helps. The request generation counter of ADR 0025 D4 still drops a replaced request's late answer, so it cannot change the state.

### D2: The link only opens the pane (P1, P2)

**Open System Settings** calls `SMAppService.openSystemSettingsLoginItems()`, a documented API that works in the sandbox and opens Login Items & Extensions. It changes no state. The OS still asks the user, with an administrator password, to allow the extension. The button shows only while the state is awaiting approval or denied, and not for a removal: macOS asks for the password in its own prompt, and the pane's switch would turn the extension back on.

### D3: Recovery steps are fixed, localized text (P5)

Each state, and each failure remedy that needs the user to act, has a fixed list of steps. A step names only UI labels, never an error name or description. When no step applies (approved, not requested, unknown with no failure), the section stays hidden. Failure steps come first, then the approval steps, then the filter configuration steps. A failed removal has removal steps of its own, and the steps of a failed activation stop once the OS reports the extension enabled.

### D4: macOS only, until iOS and tvOS have an extension

The Network Filter tab stays macOS only (ADR 0025 D1). NET-024 (URL filter) and NET-025 (packet tunnel) add the iOS and tvOS states to the same model: the configuration permission prompt and its denial.

## Alternatives considered

- **An `x-apple.systempreferences:` URL to the extension list.** It can land one click closer. Rejected (P2): it is undocumented and can change in any macOS update.
- **A shared cross-platform state model now.** Rejected: iOS and tvOS have no extension to report on, so the code would ship untested and unused.
- **Keep the single guidance text.** Rejected: it does not cover a policy block, a pending restart or a wrong app location.

## Consequences

- RECOVERY.md names **Open System Settings** for a denied or turned-off extension.
- A removal that waits for approval reads as awaiting approval, with the password step only. A removal that fails gets removal remedies, for example **Turn Off Network Filter** or a request to remove the profile that keeps the extension; it never asks the user to allow the extension.
- NET-006 (diagnostics) can report the approval state as it is.
- NET-026 (consent screen) keeps the approval state and steps after its own screen.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `NetworkFilterViewModelTests` (approval state cases) | Test | Every install state and status maps to one approval state; a failed query gives unknown; a policy refusal does not outlive an enabled extension; a replaced request's late answer does not change the state; a first poll of disabled or awaiting approval shows the state and steps | D1 |
| `NetworkFilterViewModelTests` (settings link cases) | Test | The link calls the service once when allowed, and never when approved, unknown, not requested, or for a removal; it changes no state | D2 |
| `NetworkFilterViewModelTests` (recovery step cases) | Test | Every state and every remedy that needs action has its own steps, in the D3 order; approved and not requested have none | D3 |
| `AppCoordinatorTests` (Network Filter tab) | Test | The tab is refused off macOS | D4 |
| Manual check on the test VM | Review | Deny approval, reopen the app, and check the state, the steps and the pane that the button opens | D1, D2 |
