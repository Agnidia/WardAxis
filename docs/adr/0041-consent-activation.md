# ADR 0041: Consent before activation, and withdrawal

## Status

Accepted on 2026-12-16 (NET-026, #38).

Amended on 2026-12-22 (NET-027, #39): the Safari extension gives block rules without a consent component. See [ADR 0042](0042-safari-blocking-rules.md) and [D1](#d1-one-consent-per-component-that-the-app-can-activate-t1).

Amended on 2026-12-22 (NET-028, #40): withdrawing the URL filter consent also clears the Safari block rules, which come from the same policy document. See [ADR 0043](0043-safari-rule-updates.md) D3.

## Context

App Review asks for consent before any monitoring, and for every network extension to be explained before the system prompt. [ADR 0013](0013-privacy-disclosures.md) D4 decided one consent screen per component. [ADR 0025](0025-system-extension-lifecycle.md), [ADR 0026](0026-filter-configuration.md) and [ADR 0040](0040-packet-tunnel-dns-filter.md) D7 used confirmation dialogs until NET-026. The URL filter switch and the DNS routing switch had none. The acceptance criterion of NET-026 is: *given a fresh install, when the app launches, then no provider starts before consent*. Its second requirement: *withdrawing consent turns protection off*.

| Constraint | Source |
|---|---|
| Consent before any filter, tunnel or agent activation | Guidelines 5.1.1, 2.5.14; roadmap §1.1 |
| One consent screen per component, with the [PRIVACY.md](../PRIVACY.md#consent-copy) copy | [ADR 0013](0013-privacy-disclosures.md) D4 |
| The approval state and recovery steps stay after the consent screen | [ADR 0029](0029-approval-status-recovery.md), Consequences |
| No required-reason API without a privacy manifest entry | [ADR 0013](0013-privacy-disclosures.md) D2, [PRIVACY.md](../PRIVACY.md) |
| Every protection can be turned off and removed | roadmap §1.4 |

Trust boundary: TB2 (the host app, its embedded components and their data). See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| T1: A provider starts without consent | A switch or a new code path saves an enabled configuration before the user read what the component sees |
| T2: A consent record that the user never gave | A launch argument, a file restored from a backup of another device, or a record for older consent text grants consent |
| T3: The consent file redirects or hangs the app | The file is replaced with a link, a FIFO or a large file |
| T4: Withdrawal leaves protection running | The record goes, but the configuration or the system extension stays active |
| T5: A provider runs with no visible consent | A configuration from an earlier install is still enabled and the app says nothing |

## Decision

### D1: One consent per component that the app can activate (T1)

`ConsentComponent` has `networkFilter` and `dnsProxy` (macOS), `urlFilter` (macOS, iOS) and `packetTunnel` (iOS, tvOS). The Agent login item, the transparent proxy, Safari and Mail join the list only when the app can activate them; until then their shells stay fail-closed ([ADR 0005](0005-extension-shells.md) D2). The Safari extension is the exception since NET-027: the user turns it on in Safari, and its block rules read no page. It joins the list before it reads page text. Each component has a `copyRevision`. A record of a lower revision reads as no consent, so changed text asks again.

### D2: A typed file in the app's container that fails closed (T2, T3)

`ConsentStore` keeps `consent.json` in `<Application Support>/<bundle identifier>/Consent/` (Caches on tvOS, the only local storage tvOS keeps). The directory is `0700` and the file `0600`. The file is read through `BoundedFileReader`: no link followed, no blocking, regular file only, at most 4 KiB. It is decoded into typed records with a schema version. A file that is missing, unreadable, too large, a link, undecodable or of another schema reads as no consent. A write goes to a temporary file that `rename(2)` puts in place. The directory is excluded from backups, so a restore to another device asks again. On iOS and tvOS the file goes away with the app, so a reinstall starts without consent. A macOS container outlives the app, so a reinstall there keeps the consent, as it keeps the system's network configurations; **Withdraw Consent** or deleting the container removes it. A tvOS purge of Caches reads as no consent and turns nothing on.

### D3: One gate in front of every activation (T1)

`ConsentGateModel.perform(_:)` asks the store each time. With consent it runs the action. Without consent it shows `ConsentView` and keeps the action. **Allow** records consent, then runs the action once. **Not Now**, or a record that could not be saved, runs nothing. Each tab sends its activation through the gate:

| Tab | Gated action |
|---|---|
| Network Filter | extension activation, filtering on |
| DNS Protection (macOS) | extension activation, routing on |
| URL Filter | filter on |
| DNS Protection (iOS, tvOS) | tunnel on |

The consent screen replaces the confirmation dialogs. Turning off, removal and removing a foreign configuration are not gated, because they are the safe direction. The approval state and the recovery section stay on the tab after the consent screen (ADR 0029).

### D4: A configuration that is on without consent asks again (T5)

When a tab loads and its own configuration is enabled but the store has no consent, the tab shows a review banner with **Review**, which opens the consent screen, and the tab's own off switch. The provider keeps running and the tab still re-saves the policy, because the re-save only updates a running provider and starts nothing. Turning it off at launch would drop a protection that the user may still want, without asking.

### D5: Withdrawal removes the record first, then the protection (T4)

Settings lists the granted components of the platform with **Withdraw Consent**. After a confirmation, the record goes first, so that no gate passes while the protection is taken down. A record that cannot be rewritten without this component makes the store delete the whole file, which asks again for every component. Only a file that cannot be deleted either keeps the record, and Settings reports it. Then the component's own configuration is removed, and on macOS its system extension is deactivated when it is installed; macOS asks for an administrator password. An `unsupportedPlatform` error is ignored. Any other failure shows a fixed message.

On macOS the main window hides its title bar and with it the Home toolbar, so **WardAxis → Settings…** (⌘,) opens Settings. Each configuration service announces its own successful save or removal to its change streams (`OwnChangeWindow.announceWrite`), and an open tab reads the state again: otherwise the quiet window that hides the app's own notifications would also hide a removal done from Settings, and the tab would still show the protection on.

## Alternatives considered

- **`UserDefaults`.** No file code. Rejected (T2): it is a required-reason API that every manifest declares as unused, and a `-key value` launch argument writes into its argument domain, which would grant consent from the command line.
- **The Keychain.** Other apps cannot change it. Rejected (T2): on iOS an item outlives an uninstall, and a synchronizable or backed-up item moves to another device, so a reinstall or a new device would inherit consent.
- **A gate inside each configuration service.** No caller could bypass it. Rejected: removal and the policy re-save must work without consent, and the views are the only callers of the activating methods; the gate model is one place that the tests pin.
- **Turn off an own configuration that has no consent at launch.** Strictly fail-closed. Rejected (D4): it silently drops a protection that the user may still want; the banner asks instead.
- **Withdraw by turning off only.** Keeps the system extension. Rejected (T4): the configuration and the extension would stay, and the user asked for protection to stop.

## Consequences

- [PRIVACY.md](../PRIVACY.md#consent-copy) stays the source of the text; `L.Consent` in `Localizable.xcstrings` carries it. A text change raises the component's `copyRevision`.
- The consent file is on-device data that is never collected; PRIVACY.md lists it.
- The `URLFilterDeviceUITests` device check accepts the consent screen before the system prompt.
- On tvOS the consent screen is a form: the Siri Remote moves only between focusable items, and a list row shows its focus where a bare text does not, so each paragraph is a row at the system text size and the two buttons are rows below. The other platforms keep the pinned buttons under scrolling text.
- The telemetry switch stays off until its sink exists (PRIVACY.md); it is not a `ConsentComponent`.
- An own write reaches every listener of the same service, the one that made it included; that listener reads once more. The read is an own call, so it does not repeat.
- Settings and the open tab drive the same system extension service. A withdrawal replaces a request that the tab still waits on, and the tab reads the new state at its next poll; a last outcome that the polled state contradicts, such as "activated" for a removed extension, is cleared.
- The announcement is a NotificationCenter post matched by the writer's identity. Its observers register on their own task, so a write in the moment a stream starts can go unseen until the next system notification. A subscriber registry in each service would close that gap; it waits for a third listener of the same service.
- On macOS one coordinator serves every window, so ⌘, opens Settings in each. The command does nothing while a sheet is open, because a second sheet would wait unseen. A `Settings` scene would remove both limits.
- Nothing in the type system stops a future caller of `setEnabled(true)` or `activate()` from skipping the gate; the view model tests pin each call site. A value that only the gate can create, required by those methods, would make the rule mechanical.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `ConsentStoreTests` | Test | Round trip and modes; missing, malformed, other schema, older revision, oversize, link, FIFO and directory read as no consent; withdrawal removes the record | D1, D2 |
| `ConsentGateModelTests` | Test | Nothing runs without a recorded consent; decline and a failed record run nothing; accept runs the action once; the store is asked each time | D3 |
| `NetworkFilterViewModelTests`, `DNSProxyViewModelTests`, `URLFilterViewModelTests`, `PacketTunnelViewModelTests` | Test | No activation without consent; an enabled configuration without consent shows the review and still re-saves | D3, D4 |
| `ConsentSettingsModelTests`, `ProtectionWithdrawalTests` | Test | Record first, then removal and deactivation; an extension not installed or already uninstalling is not removed again; failures shown; `unsupportedPlatform` ignored | D5 |
| `AppContainerTests` | Test | The production container uses `ConsentStore`; `protectionWithdrawal()` removes the extension of the component withdrawn and never the other one | D2, D5 |
| `SystemExtensionLifecycleModelTests` (outside changes) | Test | A finished outcome that the OS state contradicts reads as no request; a state read before the outcome does not reset it | D5 |
| `PacketTunnelConfigurationServiceTests` (announced writes) | Test | A save reaches another listener inside the quiet window; another service's write does not | D5 |
