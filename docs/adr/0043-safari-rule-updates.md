# ADR 0043: Safari rule updates after a policy change

## Status

Accepted on 2026-12-22 (NET-028, #40). The acceptance criterion passed on an iPhone (iOS 27.3) and in the macOS VM (macOS 27.2.1) on 2026-12-23. The VM check of a change while Safari is closed is open; see the results log in [TEST-DEVICES.md](../TEST-DEVICES.md). Amends [ADR 0042](0042-safari-blocking-rules.md).

Amended on 2026-12-23 (NET-029, #41): the app shows which policy the extension serves. See [ADR 0044](0044-safari-rule-status.md).

## Context

The Safari extension of [ADR 0042](0042-safari-blocking-rules.md) asks for its block rules only when its background script starts. The acceptance criterion of NET-028 is: *given a policy update, when it is published, then Safari rules update without reinstall*. ADR 0042 left three gaps: no update signal, no version check, and no signal that clears the rules after a withdrawal.

| Constraint | Source |
|---|---|
| A containing iOS app cannot send a message to the extension's JavaScript. A macOS app can, through a port that the script opened with `connectNative` | Apple, "Messaging between the app and JavaScript in a Safari web extension", read on 2026-12-22 |
| `SFSafariApplication.dispatchMessage` launches Safari if necessary, and does nothing for a disabled extension | Apple, `dispatchMessage(withName:toExtensionWithIdentifier:userInfo:completionHandler:)`, read on 2026-12-22 |
| On iOS the background page must be nonpersistent. Safari unloads it when it is idle, and its ports go with it | Apple, "Optimizing your web extension for Safari"; `WebExtensionContextCocoa.mm`, WebKit `main`, read on 2026-12-22 |
| `browser.alarms` wakes an unloaded background page. The shortest interval is 30 s, alarms live in memory, and the API needs the `alarms` permission | `WebExtensionContextAPIAlarms.cpp`, `WebExtensionConstants.h`, WebKit `main`, read on 2026-12-22 |
| The policy file in the App Group is untrusted | [ADR 0038](0038-url-filter.md) D3 |

WebKit `main` is not the shipped Safari. The device check confirms the wake-up and the push on a real version.

Trust boundaries: TB2 (App Group) and TB6 (Safari extension and native messages). See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| R1: An old policy lifts a block | An App Group member puts back revision 3, which does not deny a host that revision 7 denies |
| R2: The update channel carries hostile rules | A crafted push message installs rules, or replaces them with none |
| R3: Protection outlives its consent | The user withdraws the URL filter consent and Safari keeps blocking |
| R4: Deletion passes as a withdrawal | A member deletes `policy.json` to clear the rules |
| R5: An update is lost | The push arrives while the script is unloaded, or during a refresh that already read the old document |

## Decision

### D1: An alarm on both platforms, and a push on macOS (R2, R5)

`background.js` creates one alarm with a period of 1 minute at each load. The alarm wakes the script, which asks the native handler as in ADR 0042 D3. So an update lands within about a minute while Safari runs, and at the next start otherwise.

On macOS the script also opens a port, and the app sends a push after it changed or withdrew the document. It sends only while Safari runs, because the call would launch Safari. The push is best effort: a lost one costs at most one alarm period.

The push carries no data, and the script never reads its content. It only means "check now". The handler stays the only source of rules, and every reply passes the checks of ADR 0042 D4. A push during a running refresh starts one more run after it.

The script replaces the rules only when they differ from the installed ones, so Safari does not compile them again every minute. A request that the handler does not answer in 20 s is dropped, so it cannot hold the next ones.

### D2: The handler refuses an older policy (R1)

The handler uses the version check of the URL filter (`URLFilterPolicyReader.adopt`, [ADR 0038](0038-url-filter.md) D3). It keeps its own record of the highest accepted policy in the extension's private container, outside the App Group. The two extensions do not share a record, so neither can lower the other's.

| App Group | Reply | Installed rules |
|---|---|---|
| A valid document with a higher revision, or the same revision and the same hosts | `rules` of the document; the record is stored first | Replaced if different |
| An older or conflicting revision, or a refused document, after a policy was accepted | `rules` of the accepted copy | The accepted ones |
| The same, with no usable record | `unchanged` | Stay |
| The withdrawal marker, with no document or one that is not accepted | `rules` with an empty list | Cleared |
| No document, without the marker | `unchanged` | Stay |

A first document that is accepted while its record cannot be stored is still served, as in ADR 0038 D3. The log names the fault.

### D3: A withdrawal is written, never inferred (R3, R4)

When the app withdraws the policy, it puts an empty file `URLFilter/withdrawn` in the App Group and then deletes `policy.json`. The next policy write replaces the document first and then deletes the marker. An accepted document wins over the marker, so an interrupted write or a leftover marker keeps the block. A damaged or older document does not, so nobody can bring withdrawn rules back with one.

The record of the accepted policy stays. An older policy is therefore still refused after a withdrawal, and the same policy works again when the user turns the filter on.

A removal through the app withdraws the document also when no configuration is saved any more. Otherwise a user who removed the filter in System Settings and then withdrew consent would keep the Safari blocks. The removal in System Settings alone withdraws nothing: an empty read of the configuration is no proof of the user's will. If the first save of a configuration fails, for example because the user declines the system prompt, the app withdraws the document that it had stored for it.

### D4: Three permissions, still no host access

The manifest adds `alarms`. It gives no access to a page or a URL.

## Alternatives considered

- **Push only.** No repeated work. Rejected (R5): iOS has no push, and on macOS Safari unloads the script and drops its port.
- **Alarm only.** One mechanism and no message path. Workable, but an update on macOS then always waits for the alarm.
- **A period of 5 minutes.** Fewer wake-ups. Rejected: a withdrawal would leave protection on for up to 5 minutes (R3).
- **The rules or the policy in the push.** One step fewer. Rejected (R2): a second path for rules would need its own checks.
- **The script keeps the revision.** No record in the handler. Rejected (R1): it needs the `storage` permission, and the check would move out of the tested Swift code.
- **Clear the rules when the document is missing.** No marker. Rejected (R4).
- **Withdraw with an audit policy of a higher revision.** No new file. Rejected: the app does not own the revision numbers, and the URL filter would refuse the next real policy.

## Consequences

- An App Group member (on macOS, X2) can still forge a policy with a higher revision, or the marker, and clear the rules. The marker adds no power, because a forged audit policy does the same. Only a signed policy closes both (roadmap ADR-011, Phase 5).
- If the marker cannot be written, the app keeps the document, Safari keeps blocking, and the removal reports a failure to the user. The consent is then already withdrawn, so to try again the user turns the filter on and withdraws once more, or turns the extension off in Safari.
- A member that writes a valid policy with a very high revision freezes the rules on that policy until the extension's container is deleted, as in ADR 0038: with the app on iOS, by hand on macOS.
- The script and the handler run about once a minute while Safari runs. On macOS an open port can keep the script loaded for longer.
- Safari must run for an update to arrive. An extension that is off gets the current rules when the user turns it on.
- The app writes a changed document only when the user turns the filter on, or opens the URL Filter tab while it is on. "Published" means this write: a policy that the app has not written cannot reach Safari.
- The push goes to the user's default version of Safari. With Safari Technology Preview as the default, a push while Safari runs launches the preview, and none is sent when only the preview runs. The alarm covers the missed push.
- The writes are not flushed to the disk. After a power loss just after a withdrawal, the document can come back without its marker.
- If Safari quits between the app's check and the push, the push launches it.
- The rules follow the document, not the URL filter's switch: turning the filter off keeps them, and removing it through the app clears them. Removing a foreign configuration does so too.
- The app shows the revision that the extension serves, and whether Safari installed it ([ADR 0044](0044-safari-rule-status.md)).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `SafariRulesReplyTests`, `URLFilterPolicyReaderTests` (`WardAxisPolicy`) | Test | Each row of the D2 table, replay, conflicting revision, damaged and unstorable record, marker as a link, FIFO or non-empty file, marker next to a document | D2, D3 |
| `Tests/SafariExtension/background.test.mjs` | Test (`node --test`) | Alarm, push, push during a refresh, failures of either channel, no update for equal rules, clearing | D1 |
| `URLFilterPolicyStoreTests`, `URLFilterConfigurationServiceTests`, `SafariRulesNotifierTests` (`UnitTests`) | Test | Marker and document order, a push only after a change, none while Safari is closed | D1, D3 |
| `EmbeddedBundlesTests` (`UnitTests`) | Test | The built manifest has exactly three permissions and no host access | D4 |
| `device-check.sh --suite safari` on an iPhone or iPad (`SafariRulesDeviceUITests`) | Device check | Update, replay, withdrawal and a second publish while Safari stays open | D1–D3 |
| `run-recorded.sh --suite safari` in the macOS VM (`run-checks.sh` steps 18 to 21) | VM check | The same, the push, the idle alarm and a change while Safari is closed | D1–D3 |
| [Safari rule update check](../TEST-DEVICES.md#safari-rule-update-check) | Manual | The steps by hand | D1–D3 |
