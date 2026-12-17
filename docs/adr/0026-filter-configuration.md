# ADR 0026: Content filter configuration on macOS

## Status

Accepted on 2026-12-03 (NET-002, #23). Supersedes [ADR 0025](0025-system-extension-lifecycle.md) D3 and [ADR 0006](0006-debug-system-extension-activation.md) D3 for the filter configuration. Extension activation still saves no configuration.

Amended on 2026-12-04 (NET-003, #24): the configuration carries the policy document under one vendor key, and the provider now runs. See [D2](#d2-the-app-saves-one-shape-to-its-own-provider-only-t2), [D6](#d6-macos-is-the-only-store-and-the-tab-follows-it-t6) and [ADR 0027](0027-content-filter-provider.md) D2.

Amended on 2026-12-06 (#30): `FilterPolicyLoader` and `FilterVendorConfiguration` moved to `WardAxisPolicy` as `ProviderPolicyLoader` and `ProviderPolicyConfiguration`, read through `ProviderPolicyDocument`; the DNS proxy shares them. See [ADR 0033](0033-dns-domain-policy.md) D6.

Amended on 2026-12-16 (#38): D1's confirmation dialog is replaced by the consent screen. See [ADR 0041](0041-consent-activation.md) D3.

## Context

NET-002 needs a content filter configuration that the user can turn on and off, and that persists across relaunch. Until now the app saved no network configuration (ADR 0006 D3, ADR 0025 D3).

| Constraint | Source |
|---|---|
| Persisted configuration; enable and disable | #23, [roadmap 1.1](../../roadmap/01-network-security.md#11-network-extension-infrastructure) |
| Given an activated extension, when the filter is enabled, then the configuration persists across relaunch | #23 |
| A consent screen precedes any filter activation | NET-026, App Review guidelines 5.1.1 and 2.5.14 |
| A shell refuses to start until its provider ships | [ADR 0005](0005-extension-shells.md) D2; NET-003 |
| Error messages do not expose system internals | [AGENTS.md](../../AGENTS.md), `rules/security.md` |

Trust boundary: TB2 ([THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries)), at the host app and the macOS network preferences. An enabled configuration makes macOS send every socket flow of the Mac to the NetworkFilter extension, which runs as root.

| Threat | Example |
|---|---|
| T1: One click or a UI script turns on system-wide filtering | A stray click on the switch, or an accessibility script, saves an enabled configuration |
| T2: The configuration names a foreign provider | A wrong build setting, or a configuration from another app version, points the filter at a bundle the app did not review |
| T3: Flows reach a provider that is not running | The configuration is enabled while the extension is not installed or not approved |
| T4: A configuration outlives its extension | The user removes the extension, and a filter entry for a missing provider stays in System Settings |
| T5: An error message leaks internals | The UI prints an `NEFilterManagerError` description |
| T6: The screen misstates the state | The user turns the filter off in System Settings, and the tab still shows it on |

## Decision

### D1: Enabling needs an in-app confirmation (T1)

The **Filter Network Traffic** switch only opens a confirmation dialog. `NetworkFilterViewModel.confirmEnableFiltering()` is the only path that saves an enabled configuration. macOS then asks the user to allow the filter. Turning the filter off needs no confirmation: it is the safe direction. NET-026 replaces the dialog with the consent screen.

### D2: The app saves one shape, to its own provider only (T2)

`FilterConfiguration.make` is the only configuration the app saves: socket flows on, packet filter off, and `filterDataProviderBundleIdentifier` from `SystemExtensionIdentifier.resolve` (ADR 0006 D2, fail closed). A loaded configuration whose provider is not exactly that identifier is `.foreign`. The app never adopts or overwrites it (`setEnabled` throws `foreignConfiguration`); the user can only remove it. The vendor configuration holds one key, `FilterVendorConfiguration.policyKey`, with the policy document the provider starts with, or is absent; no server address is saved ([ADR 0027](0027-content-filter-provider.md) D2). Live policy delivery is NET-004.

### D3: Only a running extension may be enabled (T3)

The switch turns on only when macOS reports the extension as enabled and the configuration has been read. An unknown state blocks enabling. So does an extension request that waits for approval: it may be a removal, and macOS reports the extension as enabled until the removal ends. Turning off stays available in every state.

### D4: Removing the extension removes the configuration first (T4)

**Turn Off Network Filter** removes the saved configuration, then deactivates the extension. The button is blocked while a configuration change is pending: a save that waits on the macOS prompt would otherwise land after the removal and name a removed extension. A failed removal does not stop the deactivation, which is the recovery path; the status shows the remedy and System Settings still lists the entry for manual deletion ([RECOVERY.md](../RECOVERY.md)).

### D5: The UI shows a remedy, never an error name (T5)

`FilterConfigurationService.map` turns an `NEFilterManagerError` into a `FilterConfigurationError`; any other error keeps only its code. `NetworkFilterViewModel.FilteringFailureReason` maps each case to a remedy: reinstall, remove the foreign configuration, try again, allow the prompt, ask the administrator. A failed read shows its remedy too, from the first read on. Logs at `privacy: .public` hold only fixed text and `FilterConfigurationError.logName`, a fixed name per case; an OS code is never logged.

### D6: macOS is the only store, and the tab follows it (T6)

The configuration lives in the macOS network preferences only. The app keeps no copy in `UserDefaults` or a file, so a relaunch reads it with `NEFilterManager.loadFromPreferences()`. The tab reads it on appear, after each write and on every `NEFilterConfigurationDidChange` that the app did not cause. The notification names no sender, and the app's own load and save post it too; a read on each one could cause the next. `OwnChangeWindow` drops a notification that arrives during an own call or within one second after it. A change made elsewhere in that window shows at the next notification or the next visit to the tab.

An enabled configuration starts the content filter provider ([ADR 0027](0027-content-filter-provider.md)). Without a policy document it runs on the audit baseline and blocks nothing, and the tab says so.

## Alternatives considered

- **Keep a copy in `UserDefaults`.** It survives a relaunch without a read from macOS. Rejected (T6): two stores can disagree, and macOS is the one that routes traffic.
- **Save the configuration during activation.** One step for the user. Rejected (T1, T3): it routes flows before the user chose filtering, and before approval.
- **Overwrite a foreign configuration.** Simpler recovery. Rejected (T2): the app would silently adopt a provider it did not name.
- **Start the shell as allow-all.** The filter would show as running. Rejected: it ships a provider with no policy; NET-003 owns it.
- **No in-app confirmation.** macOS already asks once. Rejected (T1): the first click should explain the prompt, until NET-026.

## Consequences

- RECOVERY.md and TEST-DEVICES.md list the saved filter entry and how to remove it.
- NET-003 starts the provider; NET-004 delivers the policy through the configuration; NET-026 replaces the confirmation.
- The persistence check across relaunch on a real Mac stays manual: it needs a signed build in `/Applications` and an approved extension.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `NetworkFilterViewModelTests` (filter confirmation cases) | Test | The switch opens the dialog and saves nothing; cancel saves nothing; confirm saves one enabled configuration; off saves without a dialog | D1 |
| `FilterConfigurationServiceTests` (shape and foreign cases); `NetworkFilterViewModelTests` (`A foreign configuration is never adopted, only removed`) | Test | Sockets only, own provider; any other provider, including near matches, is foreign; an invalid identifier refuses load, save and removal | D2 |
| `NetworkFilterViewModelTests` (`Filtering cannot be enabled…`) | Test | No enable unless the extension is enabled and the configuration was read; none while an extension removal waits for approval | D3 |
| `NetworkFilterViewModelTests` (removal cases, `The extension cannot be removed while a filtering save waits`) | Test | Configuration removed before deactivation; a failed removal still deactivates; no removal while a save is pending | D4 |
| `FilterConfigurationServiceTests` (mapping, `A logged error never carries an OS code`); `NetworkFilterViewModelTests` (`Every configuration error maps…`, read failure cases) | Test | Every OS code maps; a foreign domain maps to a code only; every case has a remedy; a failed read shows one | D5 |
| `NetworkFilterViewModelTests` (relaunch and change cases); `FilterConfigurationServiceTests` (own-change window cases); manual steps 8–9 of [TEST-DEVICES.md](../TEST-DEVICES.md#system-extension-approval-macos-vm) | Test, review | A second view model over the same store reads the enabled configuration; a change is read again; own calls do not trigger a read; on the VM the entry survives a relaunch and the tab does not read in a loop | D6 |
