# ADR 0025: Shipped NetworkFilter system extension lifecycle

## Status

Accepted on 2026-12-03 (NET-001, #22). Supersedes [ADR 0006](0006-debug-system-extension-activation.md) D1. ADR 0006 D2–D6 stay in force.

D3 superseded by [ADR 0026](0026-filter-configuration.md) on 2026-12-03 (#23) for the filter configuration: the Network Filter tab saves it after a separate confirmation. Activation itself still saves none.

Amended on 2026-12-16 (#38): D1's confirmation dialog is replaced by the consent screen. See [ADR 0041](0041-consent-activation.md) D3.

## Context

NET-001 needs a shipped way to activate, replace and remove the NetworkFilter system extension. Until now only a DEBUG Developer section in Settings could do it (ADR 0006 D1). `SystemExtensionService` already ships and does the work.

| Constraint | Source |
|---|---|
| Activation, replacement and deactivation from the sandboxed app; user approval states | #22, [roadmap 1.1](../../roadmap/01-network-security.md#11-network-extension-infrastructure) |
| Given a clean Mac, when the user enables protection, then the extension activates after approval | #22 |
| A shipped lifecycle needs its own UI and threat review | ADR 0006 Consequences |
| A consent screen precedes any filter activation | NET-026, App Review guidelines 5.1.1 and 2.5.14 |
| Activation saves no network configuration | ADR 0006 D3, ADR 0005 D2 |
| Error messages do not expose system internals | [AGENTS.md](../../AGENTS.md), `rules/security.md` |

Trust boundary: TB2 ([THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries)), at the host app and `sysextd`. The app asks the OS to install a bundle that runs as root, outside the app sandbox.

| Threat | Example |
|---|---|
| T1: One click or a UI script installs a root extension | A stray click on Enable, or an accessibility script that drives the app, starts an activation request |
| T2: The request names a foreign extension | A wrong build setting points the request outside the app's namespace |
| T3: An activated extension carries traffic | The approved filter receives flows with no reviewed policy |
| T4: A stale answer misstates the state | A replaced request fails late as superseded, and the screen shows a failure while the extension is enabled |
| T5: An error message leaks internals | The UI prints an OS error case name or description |
| T6: The control appears where it cannot work | iOS or tvOS shows a tab that only fails |

## Decision

### D1: A Network Filter tab on macOS, after an in-app confirmation (T1, T6)

The tab bar shows Home, Decisions and, on macOS only, Network Filter. `AppCoordinator.Tab.isAvailable` is `false` for `networkFilter` off macOS, and `switchTab(to:)` refuses an unavailable tab. No deep link opens the tab. **Turn On Network Filter** only opens a confirmation dialog; `NetworkFilterViewModel.confirmEnable()` is the only path to an activation request. The OS then requires the user to allow the extension in System Settings with an administrator password. NET-026 replaces the dialog with the consent screen. The Developer section of Settings and `SystemExtensionDebugViewModel` are removed, so the app has one control, not two.

### D2: The identifier check is unchanged (T2)

ADR 0006 D2 applies as is: `SystemExtensionIdentifier.resolve` fails closed, and the app sends no request.

### D3: Activation still saves no network configuration (T3)

ADR 0006 D3 applies as is. NET-002 adds the filter configuration with its own review. The screen says that the extension filters no traffic until filtering is configured.

### D4: Replacement follows app updates (T4)

The request delegate answers `.replace`. The OS offers a replacement only for the extension embedded in this signed app, so an App Store update replaces the installed extension. A request awaiting approval may be replaced by a new one; a generation counter ignores the late answer of the old request, and a polled state ends a wait that the OS finished without a callback (ADR 0006 D6). Removal needs no confirmation: it is the safe direction, and it stays available when the state query fails, as a recovery path.

### D5: The UI shows a remedy, never an error name (T5)

`NetworkFilterViewModel.FailureReason` maps every `SystemExtensionError` to a remedy the user can act on: move the app to `/Applications`, reinstall, a policy blocks it, an administrator must approve, cancelled, replaced, no result. An unmapped OS error shows only its numeric code. Logs keep the mapped case at `privacy: .public`, as before.

## Alternatives considered

- **Keep the control in Settings.** Settings is a sheet behind a toolbar button, and the extension is the core of the product. Rejected: a tab makes the state visible.
- **A card on Home.** Rejected by the product owner in favor of a tab.
- **No in-app confirmation.** The OS approval prompt already stops a silent install. Rejected (T1): the first click should explain the prompt that follows, until NET-026 adds the consent screen.
- **Wait for NET-026.** The acceptance criterion of #22 then stays open. Rejected.
- **A tab on every platform with an "unavailable" message.** Rejected (T6): iOS and tvOS get URL filter and packet tunnel controls of their own.

## Consequences

- RECOVERY.md and TEST-DEVICES.md name the Network Filter tab in place of Settings → Developer.
- NET-005 adds a direct link to System Settings and recovery steps ([ADR 0029](0029-approval-status-recovery.md)). NET-006 adds diagnostics. NET-026 replaces the confirmation dialog.
- The approval steps stay manual: they need a signed build in `/Applications` and a user approval.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `NetworkFilterViewModelTests` (confirmation cases) | Test | Enable opens the dialog and sends nothing; cancel sends nothing; confirm sends one request; no request while the OS has not answered | D1 |
| `AppCoordinatorTests` (Network Filter tab) | Test | Tab order and stack; the tab is refused where it is unavailable (runs on macOS and iOS) | D1 |
| `SystemExtensionIdentifierTests` | Test | A malformed or foreign identifier fails closed | D2 |
| Manual step 7 of [TEST-DEVICES.md](../TEST-DEVICES.md#system-extension-approval-macos-vm) | Review | System Settings → Network → Filters lists no WardAxis filter after activation | D3 |
| `NetworkFilterViewModelTests` (replacement and reconcile cases) | Test | A replaced request's late outcome is ignored; a polled state ends a pending approval; removal stays available when the state is unknown | D4 |
| `NetworkFilterViewModelTests` (`Every error maps to a remedy…`) | Test | Every `SystemExtensionError` case maps to a remedy | D5 |
