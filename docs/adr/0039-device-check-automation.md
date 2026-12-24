# ADR 0039: Device check automation

## Status

Accepted on 2026-12-09 (follow-up of NET-024, #36).

Amended on 2026-12-10 (NET-025, #37): a fourth mode, `dns-tunnel` (also in `all`), runs `DNSTunnelDeviceUITests` on iPhone, iPad and Apple TV. It may answer only the system prompt that names WardAxis and mentions VPN (Allow in the test, Don't Allow for one a failed run left open), and `device-check.sh` runs `testTurnTunnelOff` after a failed or interrupted run (D1, D4). The check reads a DEBUG lookup probe on the DNS Protection tab, because tvOS has no Safari. On iOS the passcode after the VPN prompt stays a person step (D5).

Amended on 2026-12-23 (NET-028, #40): the runs select their checks from the uncommitted files (D6), the mode is a list of suites, and a `safari` suite and VM group check the Safari rules of [ADR 0043](0043-safari-rule-updates.md). The suite turns the URL filter on to store a policy, so it may answer that filter's prompt too (D1), and `testTurnFilterOff` also runs after a failed `safari` run (D4).

Amended on 2026-12-24 (NET-029, #41): one preflight lists what a person must do before a run, the VM checks can run without a person (D7), and a `url-filter` run makes its own PIR settings (D8). The operator of D7 is proven on the recorded dialogs of one VM run; its first live run is open.

## Context

Each device check ran by hand: a person turned switches on and off, accepted system prompts, opened Safari and read the result. The URL filter checks of [ADR 0038](0038-url-filter.md) took about 20 round trips per device, and a person had to describe each screen. A screen nobody looked at closely was a check nobody ran. The refusal loop of ADR 0038 D3 was found only by chance.

| Constraint | Source |
|---|---|
| The `WardAxis` scheme tests in Release, where the `-WardAxis*` DEBUG launch arguments do nothing | `WardAxis.xcscheme`, [ADR 0006](0006-debug-system-extension-activation.md) |
| No device identifier in the repository | [TEST-DEVICES.md](../TEST-DEVICES.md#rules) |
| macOS lets no script approve a system extension; iOS lets no UI test enter the passcode | [TEST-DEVICES.md](../TEST-DEVICES.md#system-extension-approval-macos-vm) |
| The PIR token stays out of the repository and out of logs | ADR 0038 D4 |
| The quality gate stays fast and needs no device | [AGENTS.md](../../AGENTS.md#quality-gates-run-before-pr) |

Trust boundary: the lab test runner. Code on the development Mac drives a paired lab device through XCUITest and `devicectl`, and reads back screenshots, a screen recording and one record from the URL filter extension's container. See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| A1: A test taps a system prompt outside the lab | The normal gate runs on a developer's own iPhone, and a UI test accepts a URL filter or VPN prompt there |
| A2: Captured screens leak | A screenshot or recording that shows hosts, page content or notifications is committed or uploaded with a run |
| A3: A report leaks secrets | The report prints the PIR token, the policy document or the device UDID |
| A4: A check passes on the wrong screen | A pixel-only comparison accepts Safari's "server not found" page as the block page, because both are mostly white |
| A5: A run leaves the device filtered | A failed run leaves the URL filter on after the PIR server stops, so every site fails on that device |
| A6: A partial run reads as a full one | A change in a new folder selects no check, and the run reports a pass |
| A7: The VM misleads the program that clicks for the person | Text on the VM's screen makes it click or type outside the VM, or hand out a password |
| A8: A step that nobody took reads as a pass | The operator does not find a dialog, and the checks after it report on the old state |

## Decision

### D1: A separate Debug scheme and an explicit mode switch (A1)

The device checks run only from the shared scheme `WardAxisDeviceChecks`. Its test action uses Debug and the test plan `deviceChecks.xctestplan`, which holds only `UITests`. The `WardAxis` scheme and `testPlan.xctestplan` stay unchanged.

Each suite skips unless the environment variable `WARDAXIS_DEVICE_CHECKS`, a comma-separated list, holds its name: `tour`, `url-filter`, `dns-tunnel` or `safari`. A list with an unknown name counts as empty. A UI test taps the URL filter prompt only when the list holds `url-filter` or `safari`, and the VPN prompt only with `dns-tunnel`. Only `scripts/device/device-check.sh` sets the mode. The normal gate never sets it, so on any other run the suites skip and no prompt is touched.

### D2: Text checks before pixel checks (A4)

`scripts/device/compare-screens.swift` checks each named screenshot in two ways:

| Check | Rule | Fails when |
|---|---|---|
| Text | Vision text recognition; case-insensitive match of `mustContain` and `mustNotContain` from `scripts/device/expectations.json` | A required text is missing, or a forbidden text appears, such as Safari's "can't find the server" on the blocked step |
| Pixels | Per-channel tolerance and a maximum ratio of changed pixels, outside masked rectangles (status bar, timestamps) | The ratio is above the limit, or the size changed |

A screenshot without a baseline is reported as new, not as a pass. A run in which every suite skipped or no screenshot was exported fails, so a mode switch that never reached the runner cannot pass. `--accept` refuses to take a failed screenshot as the baseline. A check that the text decides never depends on the pixel diff alone. Pages whose content can vary, such as Safari pages, have the pixel diff off. The tool bounds the expectations file and each decoded image, and prints only the rule strings that matched or failed, never the recognized text.

### D3: Captured output stays local (A2, A3)

Runs and baselines go to `.device-checks/`, which `.gitignore` excludes. Screenshots and recordings are never committed, attached to an issue or uploaded. The report holds the model, OS version, suite, test counts, the comparison table, the accepted URL filter revision and whether a document is present, and PIR request counts per path. It never holds the PIR token, `local.xcconfig`, the policy document, page text or a log line. The script copies the extension's `accepted-policy.json` to read the revision, then deletes the copy.

### D4: The run always ends clean (A5)

`URLFilterDeviceUITests` turns the filter off in its teardown, also when a step fails. When the run is interrupted or the tests fail, `device-check.sh` runs `testTurnFilterOff` on its own, and reports a person step if it cannot confirm the filter is off. `device-check.sh` starts the PIR server only for the `url-filter` suite and stops it in an exit trap that runs after `xcodebuild` returns.

### D5: One person step per device

The first approval of a URL filter can ask for the passcode, and a system extension in the macOS VM needs System Settings. No test enters a passcode or a password on an iOS device. The script reports such a step as a person's step; the VM keeps the procedure of [AGENTS.md](../../AGENTS.md#test-on-the-vm), with `scripts/vm/run-recorded.sh` taking a screenshot of the UTM window at each checkpoint of `run-checks.sh`.

### D6: A run checks what changed, and says what it left out (A6)

A full VM run takes 22 steps with an operator. So both runners check by default only what the uncommitted files touch, and take `--suite all` for everything. `scripts/lib/changed-checks.sh` maps each path to VM groups and device suites with one fixed table.

| Case | Result |
|---|---|
| A path the table does not know | Every check runs |
| Shared policy code, build settings, entitlements | Every check runs |
| Documents, unit tests, the scripts | No check |
| Nothing selected | Exit 3 and the reason, never a pass |
| A selected suite lacks its server settings | The others run, the report says "NOT RUN", exit 1 |

A VM group sets up what it needs and removes it at its end, so any selection starts from a clean state. The report lists the selection and the file behind each entry. Commits are not compared: a committed change needs `--suite all` or the name of its check.

### D7: The VM checks can run without a person (A7, A8)

`run-recorded.sh --auto` replaces the person of D5 in the VM. The person steps on iOS devices stay.

| Part | Runs in | Does |
|---|---|---|
| `scripts/preflight.sh` | Mac | Lists what is missing before a run: disk, VM, ssh, Accessibility, ports, Keychain item; for a device its lock state, Docker and the network. Changes nothing |
| `run-checks.sh --auto` | VM | Prints `OPERATOR NUMBER ACTION` where it asks a person otherwise, and waits up to 150 s for `NUMBER ok` or `NUMBER no` |
| `vm-operator.sh` | Mac | Takes one action of a closed list: reads the UTM window with Vision text recognition, clicks with Orca |

- **The VM's screen is untrusted (A7).** Its text is only compared with fixed strings, and selects one of the fixed clicks of the action that runs. Each click goes to the UTM window titled `macOS`, and a point outside that window is refused. The action names and the host come from the VM's output and are matched against the closed list and a pattern.
- **The password** of the VM test account is in the login Keychain of the Mac, never in the repository, a log or the VM scripts. It is typed only for an action that expects the system extension password dialog, while that dialog shows, once. After a refused password the operator takes no more steps in that run. A program in the VM can fake the dialog and get it. We accept that: the password opens only this VM, and the account must use it nowhere else.
- **Nothing is assumed (A8).** A step that the operator cannot take, an answer that does not come and a question it cannot answer are each a failed check. The number ties an answer to its question, so a late one does not count for the next.
- **One exception** can end without a click: `allow`, `confirm-removal` and `approve-*`, because macOS does not always ask. The steps after them check the resulting state.
- **The current code runs.** `--auto` refuses to start while an earlier `serve-build.sh` still serves, because the VM would then test an old build. Without `--auto` the report names it.

### D8: Each `url-filter` run makes its own PIR settings (A3)

`device-check.sh` makes a random token, binds the server to the LAN address of the Mac, and writes both to `Configurations/local.xcconfig` (ignored by git, mode 0600) for the run. It deletes the file at the end. It never changes a `local.xcconfig` that it did not write; then the tester sets `PIR_AUTH_TOKEN` and `PIR_BIND` as before. An `-xcconfig` file or build settings as arguments are no option for the token: `xcodebuild` prints both into its log.

The report counts PIR requests without the health checks of the container, which mark their requests with `?probe=container`. Without that, a device that never reached the server looked like one that did.

### D9: The suites set the Safari extension switch

`safari` needs the WardAxis extension on and `url-filter` needs it off. Apple offers no command for the switch, so `setSafariExtension(on:)` opens Settings, finds each page by its identifier, and taps switches only on the page of the WardAxis extension. It acts only when the run names one of the two suites. The switches must then hold the wanted state, or the suite fails, so no check runs with the wrong setup. The state stays after the run. A passcode, and a device whose iCloud sync turns the switch back, stay with a person.

## Alternatives considered

- **Press the buttons of the macOS prompts through Accessibility in the VM.** No screen reading. Rejected: macOS takes no scripted approval of a system extension, so the clicks must come from outside the VM.
- **Fixed click positions.** Simplest. Rejected: a window that opens elsewhere gets a click that nobody meant (A7), and a miss is not noticed (A8).
- **A management profile that approves the extension in advance.** No prompts. Rejected: it needs an MDM enrollment of the VM, and the checks must show the approval that a user sees.

- **Compare with `develop`.** Covers the whole branch, commits included. Rejected by the owner on 2026-12-23: the runs should follow the work in hand, and `--suite all` covers the branch.
- **Remember the last passed run per device.** The shortest runs. Rejected: a record per device and VM can go stale after a reinstall or a restored snapshot, and would then skip a needed check.
- **Select single steps.** Fewer steps than a group. Rejected: the steps of a group depend on the state the earlier ones leave.
- **Manual checks only.** No new code. Rejected: slow, and a screen nobody reads closely passes unchecked (A4).
- **Baselines in the repository.** Every clone compares against the same images. Rejected: screenshots can show hosts and notifications (A2), and they differ per device and OS build, so they would churn in every PR.
- **Pixel comparison only.** Simple and exact. Rejected: a blank error page and a blank block page look alike (A4).
- **Run the device suites in the normal scheme.** One scheme fewer. Rejected: the normal scheme tests in Release, where the demo arguments do nothing, and the gate would tap prompts on any device it runs on (A1).

## Consequences

- One command runs the checks per device and leaves named screenshots, a recording and a report.
- The baseline of a device is accepted by a person (`--accept`) after they read the screenshots of a run.
- The first URL filter approval and every system extension approval still need a person.
- A new screen needs a checkpoint name in a UI test and an entry in `expectations.json`.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `xcodebuild -scheme WardAxis test` on macOS: the new suites skip | Test | Mode switch off in the gate | D1 |
| `compare-screens --self-test` | Script | Identical, changed, masked, new, text found, oversize expectations refused | D2 |
| `scripts/device/device-check.sh --suite url-filter`, interrupted with Ctrl-C during a step | Script, manual | The script runs `testTurnFilterOff`, stops the PIR server, and reports a person step if the filter may still be on; exit 1 | D4 |
| `scripts/device/device-check.sh --suite tour` with `WARDAXIS_DEVICE_CHECKS` not reaching the runner | Script | Every suite skips, no screenshot is exported, and the run fails instead of passing | D2 |
| `scripts/lib/changed-checks.sh --self-test` | Script | Table rows, an unknown path, moved, deleted and new files, a clean tree | D6 |
| `scripts/vm/vm-operator.sh --self-test` | Script | Each dialog of a recorded run, no password outside its dialog, another host's page, a page still loading | D7 |
| `scripts/vm/run-recorded.sh --suite all --auto` | Script, VM | The full run without a person; every action taken and every question answered. Open | D7 |
| `scripts/device/device-check.sh --suite url-filter` without PIR variables | Script, device | The run makes and deletes its settings, and the token is in no log. Open | D8 |
| `scripts/device/device-check.sh --suite all` on a supervised iPad without a passcode | Script, device | Both suites pass in one run and nobody touches the device | D9 |
| `git check-ignore .device-checks/` | Script | Captured output stays local | D3 |
| Review of `report.md` after a run | Manual | No token, document, page text or UDID | D3 |
