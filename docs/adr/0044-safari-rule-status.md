# ADR 0044: Safari rule status and overflow report

## Status

Accepted on 2026-12-23 (NET-029, #41). The VM and iPhone checks passed on 2026-12-24 ([results log](../TEST-DEVICES.md#results-log)). Amends [ADR 0042](0042-safari-blocking-rules.md) D3 and D4, and [ADR 0043](0043-safari-rule-updates.md).

## Context

The acceptance criterion of NET-029 is: *given a policy over the rule limit, when rules are compiled, then an overflow is reported*. The limit check exists ([ADR 0042](0042-safari-blocking-rules.md) D1), but an overflow went to the extension's log only. The app also could not show which policy revision Safari runs, or that Safari did not take a rule set.

| Constraint | Source |
|---|---|
| A containing iOS app cannot send a message to its Safari extension, so the app cannot ask for a status | [ADR 0043](0043-safari-rule-updates.md), Context |
| When WebKit cannot load new dynamic rules, it rolls its store back, loads the old rules and reports success. `getDynamicRules` reads the same store | `WebExtensionContextAPIDeclarativeNetRequest.cpp`, WebKit `main`, read on 2026-12-23 |
| A policy blocks at most 16,384 hosts (256 rules of 64 hosts), and `URLFilterPrefilter` holds no more | `PolicyLimits`, `URLFilterPrefilter.maximumKeywordCount` |
| Any member of the App Group can write to its container | [ADR 0038](0038-url-filter.md) D3 |

WebKit `main` is not the shipped Safari.

Trust boundaries: TB2 (App Group) and TB6 (Safari extension and native messages). See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| H1: A policy is not in force and nobody sees it | A policy over the limit is refused, or WebKit keeps the old rules and reports success |
| H2: A forged status changes protection or hides a fault from the log | An App Group member writes "installed, no issue" |
| H3: The second message opens the native handler | A crafted message changes the policy, the record or the rules |
| H4: The status discloses the policy | The file holds a denied host |
| H5: Reporting weakens blocking | A full disk or a hung report stops the rules |

## Decision

### D1: The extension writes a typed status to the App Group (H1, H4, H5)

Before it sends each reply, the native handler updates `URLFilter/safari-status.json` (`SafariRulesStatus`, `0600`). It holds closed sets, the revision, the rule count and two times. It never holds a host, a policy identifier or an error text.

| `state` | Meaning |
|---|---|
| `serving` | The extension gives Safari the rules of `revision` |
| `withdrawn` | The app withdrew the policy; the rules are cleared |
| `noPolicy` | No document and no withdrawal. Installed rules stay |
| `kept` | The document was not applied and no accepted copy could serve. Installed rules stay |

| `issue` | Meaning |
|---|---|
| `overflow` | The policy needs more rules than the extension can serve. None of it is applied |
| `policyRefused` | The document is damaged, older or conflicting |
| `recordFault` | The private record of the accepted policy cannot be read or stored |

An issue next to `serving` means that `revision` is not the refused document's: the accepted copy serves. The status is written first, because the script's report must find it. The reply does not depend on it. A status that cannot be stored is logged and changes no rule.

### D2: One overflow is one event (H1)

The script asks every minute. `since` keeps its value while the state and the issue stay the same, also when the revision changes, so a lasting overflow is one event with a start time. The file is written on a change, and otherwise only every 10 minutes to renew `checkedAt`.

### D3: The script reads the rules back and reports a fixed result (H1, H3)

A reply with rules now names its policy: the revision as text, because a JavaScript number cannot hold every `Int64`, or `withdrawn`. After an update `background.js` reads the dynamic rules again and compares them with the ones it sent. It then sends `{"report":"installed","policy":"7"}` or `"failed"`.

The handler takes exactly this message and the request for rules, and cancels all others. A report can change only the `installation` field, and only when it names the policy last served. A late report is dropped. It never touches the policy, the record or the rules. A report that fails or hangs is dropped after 20 s and changes no rule.

### D4: The app shows the status and decides nothing with it (H2)

The URL Filter tab reads at most 4 KiB, follows no link, and decodes through `SchemaCodec`. A status that contradicts itself reads as unreadable. The extension carries the start time and the install result forward from the stored status, so a forged value can last there; both are for display. The tab always shows the time of the last check, and says that a running extension renews it about every 10 minutes (D2). No code uses the status to turn protection on or off, and the extension's log does not depend on it, so a forged status cannot silence a fault there.

### D5: A planted item costs only the status (H2, H5)

The shared `PrivateFileWriter` refuses a linked directory, so a group member cannot move the write to another place. This also covers the policy file and the consent record. The status write removes at most an empty directory at its path and never walks a tree, which would hold the reply past the script's 20 s limit. A link that is swapped in between the check and the write is not seen. The sandbox bounds where it can lead.

### D6: The tab asks the system whether the extension is on (H1, H2)

A turned-off extension leaves its last report behind, and that report can still say **Installed**. The tab therefore asks `SFSafariExtensionManager` at the same interval and shows a warning when the answer is "off". The answer comes from the system, so a group member cannot forge it. An unknown state gives no warning: a query that fails, or iOS 26.0 and 26.1, which have no such call. There the time of the last check stays the only sign. The query runs apart from the read of the report, so one that hangs does not stop it.

## Alternatives considered

- **The app compiles the rules and shows the overflow itself.** No new file or message. Rejected (H1): it shows what the policy asks for, not what the extension did.
- **The handler's reply only, with no read-back.** No second message. Rejected (H1): WebKit reports success for a rule set that it did not load.
- **`TelemetryService`.** An event channel exists. Rejected: it is opt-in usage data, and it drops every event without consent.
- **A write on every check.** No rule against repeats. Rejected: a write every minute for no news.
- **A warning when the last check is old.** Rejected (H1): a closed Safari looks the same as a turned-off extension.
- **A demo policy over the limit.** A device check of the overflow. Rejected: it needs a path around the policy validation.

## Consequences

- No document can cause an overflow today: a valid one has at most 16,384 hosts, and 64 KiB holds fewer than 11,000. The report guards a later, larger bound. Package tests prove it; a device cannot.
- A policy over the prefilter's limit is refused before it is recorded as accepted, so a smaller policy only needs a revision that the extension has not passed yet. A test keeps the prefilter's limit at or below Safari's.
- An App Group member (on macOS, X2) can forge or delete the status, and the app then shows a wrong one. The rules and the log are not affected.
- The status is a report of the past. An extension that is off, or a closed Safari, leaves the last one. The user must look at the time of the last check.
- Safari profiles share one status. It shows the result of the profile that reported last. When one profile holds the rules and another does not, the result changes at each check: each change writes the file, and the log gets an error each minute.
- A refusal of the script itself, for example for a reply that is not well formed, gives no report. The installation then stays `pending`.
- The status stays in the App Group container after a withdrawal, as `withdrawn`.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `SafariRulesStatusTests` (`WardAxisPolicy`) | Test | Overflow with and without an accepted policy, each state and issue, repeats, contradictions, stale reports, linked, oversize and damaged files | D1, D2, D4 |
| `SafariRulesRequestTests` (`WardAxisPolicy`) | Test | Only the two exact messages are taken | D3 |
| `PrivateFileWriterTests` (`WardAxisPolicy`) | Test | A linked directory is refused and its target stays as it is | D5 |
| `Tests/SafariExtension/background.test.mjs` | Test (`node --test`) | Read-back, failed and hung reports, no host in a report or log | D3 |
| `SafariRulesStatusServiceTests`, `SafariRulesStatusModelTests` (`UnitTests`) | Test | What the tab shows for each status, a missing file and an unreadable one; the warning for an extension that is off, and none for an unknown state | D4, D6 |
| `EmbeddedBundlesTests` (`UnitTests`) | Test | Still three permissions and no host access | D3 |
| `device-check.sh --suite safari` | Device check | Update, replay and withdrawal still work; the tab names the revision and the install result | D1, D3 |
| `run-recorded.sh --suite safari` | VM check | Update, replay and withdrawal still work. Steps 18 and 19 of `run-checks.sh` read revision 3 and 7 as installed in the tab, and step 21 reads the warning after the extension is turned off | D1, D3 |
