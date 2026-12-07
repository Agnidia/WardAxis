# Test devices

The physical devices and the VM that WardAxis is tested on, how to prepare each one, and the results. Roadmap task: PRE-006 ([roadmap/00-preparation.md](../roadmap/00-preparation.md)). The activation control used here is recorded in [ADR 0006](adr/0006-debug-system-extension-activation.md).

## Rules

- **No device identifiers in the repository.** Record only role, model, model identifier, OS version and build, and supervision state. Never record a serial number, UDID, provisioning UDID, ECID, IMEI, MAC address, hardware UUID, CoreDevice ID or a device name that contains a person's name. You register a UDID in the Apple Developer portal only.
- **Do not weaken the test devices.** Keep SIP on. Never run `systemextensionsctl developer on`. Never install a lab root certificate outside MDM (Phase 5).
- **Treat test devices as disposable.** Test system extensions in the macOS VM, never on the development Mac. Supervision erases an iOS device, so back it up first.

## Inventory

| Role | Model | Model identifier | OS | Build | Supervised |
|---|---|---|---|---|---|
| Development and build Mac, VM host | MacBook Air (Apple M3, 16 GB) | `Mac15,13` | macOS 27.2.1 | 26B131 | — |
| System extension test VM | macOS VM on the MacBook Air (UTM, Apple backend, 8 GB) | `VirtualMac2,1` | macOS 27.2.1 | 26B131 | — |
| Unsupervised iOS device | iPhone 16 Pro | `iPhone17,1` | iOS 27.2.1 | 24B156 | No |
| Supervised iOS device | iPad mini (A17 Pro) | `iPad16,1` | iPadOS 27.2.1 | 24B156 | Yes, by `Agnidia Lab` (Apple Configurator, no MDM) |
| Apple TV | Apple TV 4K (2nd generation) | `AppleTV11,1` | tvOS 27.2.1 | 24K157 | — |

The iPhone stays unsupervised. The roadmap requires that the URL filter works without supervision (NET, Phase 1). The iPad becomes the supervised device for the content filter and DNS proxy profiles (Phase 5).

### Collect the values

These commands print only the fields of the table.

```bash
# Mac or VM
sw_vers
system_profiler SPHardwareDataType | grep -E "Model Name|Model Identifier|Chip|Memory"
sysctl -n kern.hv_vmm_present   # 1 = VM, 0 = physical Mac

# iPhone, iPad, Apple TV (connected or paired, and unlocked)
xcrun devicectl list devices --json-output "$TMPDIR/devices.json" >/dev/null
jq -r '.result.devices[] | [.hardwareProperties.marketingName, .hardwareProperties.productType, .deviceProperties.osVersionNumber, .deviceProperties.osBuildUpdate] | @tsv' "$TMPDIR/devices.json"
rm "$TMPDIR/devices.json"   # the file also holds UDIDs and device names
```

Do not paste the full `system_profiler` or `devicectl` output anywhere: it contains the identifiers listed in [Rules](#rules).

## macOS test VM

1. Create a macOS VM on the MacBook Air in UTM with the Apple Virtualization backend. Install macOS 26 or later. Give it at most half of the host memory (8 GB on a 16 GB host).
2. Finish the setup with a local test account. Keep SIP on.
3. In the VM, read the provisioning UDID with `system_profiler SPHardwareDataType | grep "Provisioning UDID"`. Register it in the Apple Developer portal under Devices as a Mac. Do not record it anywhere else.
4. On the MacBook Air, build the `WardAxis` scheme once in Xcode with automatic signing. Xcode then regenerates the development profiles with the VM included.
5. In UTM, add a shared directory for build transfer (VM settings → Sharing; the VM must be shut down, not suspended). The guest mounts it under `/Volumes/My Shared Files`.
6. Take the [clean lab snapshot](#clean-lab-snapshot).
7. Update the VM row of the [inventory](#inventory).

## System extension approval (macOS VM)

Prerequisite: the App IDs `com.agnidia.wardaxis`, `com.agnidia.wardaxis.networkfilter` and `com.agnidia.wardaxis.dnsproxy` are registered with the Network Extensions capability (see [GETTING-STARTED.md](GETTING-STARTED.md)).

1. On the MacBook Air, build the `WardAxis` scheme in the Debug configuration for macOS.
2. On the MacBook Air, run [`scripts/vm/serve-build.sh`](../scripts/vm/serve-build.sh); add `--build` to build the Debug app first. It zips the Debug build with `ditto`, which keeps the signatures, and serves it with the VM scripts on the UTM shared network address only (`192.168.64.1:8765`). Stop it with Ctrl-C after the run.
   In the VM, fetch the scripts: `curl -fsSO http://192.168.64.1:8765/vm-scripts.zip && ditto -x -k vm-scripts.zip .`. Then run [`vm/install-build.sh`](../scripts/vm/install-build.sh): `EXPECTED_TEAM=<team ID> vm/install-build.sh`. Terminal in the VM needs Full Disk Access (System Settings → Privacy & Security), because macOS protects the sandbox data of the previous build from other apps; App Management alone is not enough. It downloads the zip, verifies the code signature and the signing team, and checks that the NetworkFilter and DNSProxy extensions are embedded under the app ID and that the development profile includes the VM. Only then does it remove the previous version: it quits the app, moves it to the Trash with Finder (which makes macOS remove its system extension), and deletes its containers, group containers, saved state and preferences. It stops when a WardAxis network configuration, profile or active extension remains, and when an old extension waits for a restart to uninstall (restart the VM and run it again). Then it installs the app into `/Applications`. The OS activates extensions only for an app in `/Applications`. Any failed check stops it with a `FAIL:` line.
3. Start a log stream in the VM: `log stream --predicate 'subsystem == "com.apple.sx"' --level info`. To be guided through steps 4 to 10, run [`vm/run-checks.sh`](../scripts/vm/run-checks.sh) in a second window instead: it says what to do at each step, then checks the extension row, the saved filter or DNS configuration (`check-state.sh --component filter|dns`), the CPU use of the open tab ([`check-state.sh`](../scripts/vm/check-state.sh), [`watch-cpu.sh`](../scripts/vm/watch-cpu.sh)) and the filter and DNS log ([`check-logs.sh`](../scripts/vm/check-logs.sh)), asks about what only the screen shows, and prints a summary.
4. Open WardAxis → Network Filter, select **Turn On Network Filter**, then **Turn On** in the confirmation. macOS shows "“WardAxis” would like to use a new network extension", and **Last request** reads **Waiting for your approval in System Settings**. **Extension state** reads **Waiting for approval**, and the Approval section explains the next step.
5. In the prompt, select **Open System Settings**; it opens the WardAxis system extension directly. **OK** only closes the prompt: then open System Settings → General → Login Items & Extensions → **WardAxis Extensions** (ⓘ) yourself. Turn on **Network Extension**, select **Done** and enter your password. Within a second, **Extension state** reads **Enabled** and **Last request** changes to **Turned on**. The same sheet lists `com.apple.networkextension.url-filter-control`, switched on: that is the URLFilter app extension, which needs no approval and does nothing without a saved configuration. If an earlier copy shows `terminated waiting to uninstall on reboot` and the switch does not stay on, restart the VM and activate again.
6. Run `systemextensionsctl list`. The `com.agnidia.wardaxis.networkfilter` row shows `[activated enabled]`.
7. Open System Settings → Network → Filters. It lists no WardAxis filter, because activation saves no configuration (ADR 0026).
8. In the Filtering section, turn on **Filter Network Traffic**, then **Turn On Filtering** in the confirmation. macOS asks to allow WardAxis to filter network content; select **Allow**. **Configuration** reads **On**, and Network → Filters lists the WardAxis filter, enabled. With no policy the provider runs on the audit baseline: `curl -sS -o /dev/null https://example.com` succeeds ([ADR 0027](adr/0027-content-filter-provider.md) D2). To check a live update, leave filtering on, quit WardAxis and open it with `open -a WardAxis --args -WardAxisDemoFilterPolicy` (DEBUG builds only), then open Network Filter. The tab saves the demo policy into the running filter: the same curl now fails, `nc -z example.com 443` still connects, and the NetworkFilter process keeps its PID ([ADR 0028](adr/0028-filter-policy-updates.md)). To check diagnostics, leave filtering on and open WardAxis with `open -a WardAxis --args -WardAxisDemoRefusedFilterPolicy` (DEBUG builds only), then Network Filter → **Diagnostics** → **Refresh**: **State** reads **Running**, **Active policy** reads **None. Every flow is denied**, and **Last error** names the refused policy with its time ([ADR 0030](adr/0030-provider-diagnostics.md)). To check a deny rule after a restart, turn filtering off and quit WardAxis, open it with `open -a WardAxis --args -WardAxisDemoFilterPolicy` (DEBUG builds only; `run-checks.sh` does this step itself), and turn filtering on again: the same curl now fails, while Safari still opens the page. Quit WardAxis and open it again: **Configuration** still reads **On**. Turn the filter off in System Settings: within a second the tab reads **Off**. Leave the tab open for a minute with nothing changing: Activity Monitor shows WardAxis near 0% CPU, so the tab does not read the configuration in a loop.
9. Select **Turn Off Network Filter**. Network → Filters no longer lists the WardAxis filter. **Last request** changes to **Turned off**, and `systemextensionsctl list` no longer shows the row as `[activated enabled]`. The OS can show it as waiting to uninstall until the next restart.
10. DNS protection ([ADR 0032](adr/0032-dns-proxy-lifecycle.md)). Open WardAxis → DNS Protection, select **Turn On DNS Protection**, then **Turn On** in the confirmation. Approve the extension as in step 5; when the list is sorted by category, the switch is **WardAxis DNS Proxy**. `systemextensionsctl list` shows `com.agnidia.wardaxis.dnsproxy` as `[activated enabled]`, and Network → Filters & Proxies lists no WardAxis DNS proxy yet. Turn on **Send DNS lookups through WardAxis** and select **Allow** in the macOS prompt: the DNS proxy is listed, enabled. `dig +short example.com` and `dig +tcp +short example.com` answer while the DNSProxy process runs: the lookup is proxied. `printf x | nc -u -w 3 <first nameserver of scutil --dns> 53` gets no reply, the DNS log reads `DNS message dropped: malformed.<case>`, and the DNSProxy process keeps its PID: the provider, not the resolver, dropped a message that does not parse. A real resolver ignores it too, so only the log line proves it. To check domain policy ([ADR 0033](adr/0033-dns-domain-policy.md)), leave DNS protection on, quit WardAxis and open it with `open -a WardAxis --args -WardAxisDemoFilterPolicy` (DEBUG builds only), then open DNS Protection. The tab saves the demo policy into the running proxy: `dig blocked.wardaxis.test` and `dig +tcp blocked.wardaxis.test` show `status: NXDOMAIN`, `dig example.com` still answers, the DNSProxy process keeps its PID, and the DNS log holds `DNS query blocked` but no name. Select **Turn Off DNS Protection**: the DNS proxy configuration is removed before the extension, and `dig` still answers through system DNS. To check the upstream resolver ([ADR 0036](adr/0036-upstream-resolver-configuration.md)), before turning DNS protection off, quit WardAxis and open it with `open -a WardAxis --args -WardAxisDemoFilterPolicy -WardAxisDemoUpstreamResolver` (DEBUG builds only), then open DNS Protection. Before, `dig @192.0.2.1 example.com` gets no answer: no host answers at TEST-NET-1. After, it and `dig +tcp @192.0.2.1 example.com` answer, because the proxy sends every lookup to 1.1.1.1; `dig @192.0.2.1 blocked.wardaxis.test` is still blocked, and the DNSProxy process keeps its PID. `run-checks.sh` steps 14 to 16 do this.
11. For a bug report, run [`vm/collect-report.sh`](../scripts/vm/collect-report.sh). It writes one file to the Desktop with the OS build, the app signature, the extension rows, the saved network configurations and the recent WardAxis and system extension log, without the UDID or private log values.
12. Run [`vm/cleanup.sh`](../scripts/vm/cleanup.sh). It stops when a network configuration still names a WardAxis extension (select **Turn Off Network Filter** and **Turn Off DNS Protection** first, or pass `--force`). Then it quits and trashes the app, deletes its data and preferences, and checks that no profile, configuration or active extension remains. Last, it looks for any file or folder still named after the app ID, with Spotlight and in `~/Library`, and lists what it finds instead of deleting it. When an extension only waits to uninstall, it exits with code 3: restart the VM and run it again. On a clean VM it removes the test scripts too (`--keep-scripts` keeps them).
13. Record the result in the [results log](#results-log). [Restore the clean snapshot](#restore-the-snapshot), or turn off Full Disk Access and App Management for Terminal if the VM stays in use.

| Status shown | Cause | Fix |
|---|---|---|
| "Move WardAxis to the Applications folder…" (`unsupportedParentBundleLocation` in the log) | The app runs from the build folder | Copy it to `/Applications` |
| "macOS refused the extension…" (`missingEntitlement` in the log) | The profile has no Network Extensions or System Extension capability | Register the capabilities on both App IDs and rebuild |
| "macOS refused the extension…" (`codeSignatureInvalid` in the log) | The bundle changed after signing | Copy the app again from a fresh build |
| "macOS refused the extension…" (`invalidIdentifier` in the log) | `WANetworkFilterBundleIdentifier` is not `<app ID>.<segment>` | Check `NETWORK_FILTER_BUNDLE_ID` in `Configurations/base.xcconfig` |
| "A system policy … blocks the extension" (`forbiddenBySystemPolicy` in the log) | A configuration profile blocks the extension | Remove the profile, or restore the clean VM copy |
| Stays on "Waiting for your approval…"; Extension state reads **Waiting for approval** | macOS has no approval recorded (`systemextensionsctl list` shows `[activated waiting for user]`). The URL filter switch being on is not the approval | Turn on **Network Extension** under WardAxis Extensions and enter your password; restart first if an earlier copy waits to uninstall |

## Supervise the iPad

Supervision erases the iPad. Back it up first.

1. Install Apple Configurator from the Mac App Store on the MacBook Air.
2. Connect the iPad by USB and unlock it.
3. Select the iPad → Prepare → Manual Configuration. Select **Supervise devices** and **Allow devices to pair with other computers**, so that Xcode can still install builds. Clear **Add to Apple School Manager or Apple Business**: it needs an Apple Business Manager account, which the team does not have before the organization enrollment (ORG-001). With it selected, Prepare fails with "cannot manage devices in Apple School Manager or Apple Business".
4. At Server, choose **Do not enroll in MDM**. Enrollment is MDM-011 (Phase 5). Skip the Apple School Manager or Apple Business sign-in.
5. Create a new organization named `Agnidia Lab` and choose **Generate a new supervision identity**. The identity is a certificate and private key. Keep it in the MacBook Air keychain and export a backup to an encrypted store. Never put it in the repository.
6. Finish Prepare. The iPad is erased and restarts.
7. Check the result: the top of Settings → General → About reads "This iPad is supervised and managed by Agnidia Lab". Update the [inventory](#inventory).

## Install a test build on iPhone, iPad and Apple TV

1. **iPhone and iPad:** connect the device and trust the Mac. Turn on Settings → Privacy & Security → Developer Mode and restart.
2. **Apple TV:** on the Apple TV, open Settings → Remotes and Devices → Remote App and Devices. Pair it in Xcode → Window → Devices and Simulators.
3. Run the `WardAxis` scheme in Debug on each device from Xcode.
4. Check that the app launches and that Settings opens. The Network Filter tab is macOS-only, so it does not appear.
5. Record the result in the [results log](#results-log).

The iOS and tvOS shells cannot be activated yet. The packet tunnel and the URL filter need a saved configuration, and that arrives in Phase 1. Enrollment behavior on iPad and Apple TV is tested with MDM in Phase 5 (MDM-011, MDM-012).

## Clean lab snapshot

A clean snapshot is a test device with no WardAxis app, extension, configuration, profile or container. Every system extension test starts from it and ends by restoring it. The removal and recovery steps are in [RECOVERY.md](RECOVERY.md).

### Take the snapshot (macOS VM)

UTM has no snapshots with the Apple backend, so the snapshot is a clone of the VM bundle. An APFS clone takes no extra space until the copies differ. The clone keeps the machine identifier of the VM, so the provisioning UDID registered in the Developer portal stays valid.

1. Start the VM and check that it is clean. Each command prints nothing:
   ```bash
   systemextensionsctl list | grep com.agnidia.wardaxis
   ls /Applications ~/Library/Containers ~/Library/Group\ Containers | grep -i wardaxis
   ```
   Then check that System Settings → General → Device Management lists no profile, and that `csrutil status` reads `enabled`.
2. Shut the VM down. Do not suspend it: a suspended VM keeps its memory state in the bundle.
3. Replace the old snapshot with a new clone:
   ```bash
   cd ~/Library/Containers/com.utmapp.UTM/Data/Documents
   rm -rf macOS-clean.utm
   cp -c -R macOS.utm macOS-clean.utm
   ```
4. Record the snapshot in the [results log](#results-log), with the macOS version and build.

Take a new snapshot after a macOS update and after a change to the shared directory. Never take one while a WardAxis build is installed.

### Restore the snapshot

1. Shut the VM down.
2. Replace the used VM with a clone of the snapshot:
   ```bash
   cd ~/Library/Containers/com.utmapp.UTM/Data/Documents
   rm -rf macOS.utm
   cp -c -R macOS-clean.utm macOS.utm
   ```
3. Start the VM, and do the checks of step 1 of [Take the snapshot](#take-the-snapshot-macos-vm).

### iPhone, iPad and Apple TV

These devices have no snapshot. Their clean state is the result of the [removal procedure](RECOVERY.md#remove-wardaxis). When that procedure does not give a clean state, erase the device:

- iPhone, iPad: Settings → General → Transfer or Reset → **Erase All Content and Settings**. The iPad then needs [supervision](#supervise-the-ipad) again.
- Apple TV: Settings → System → Reset → **Reset**.

## Results log

Add one row per run. Never delete a row: a failure is a result too.

| Date | Device | Build | Step | Result |
|---|---|---|---|---|
| 2026-11-26 | MacBook Air (development Mac), macOS 27.2.1 | Debug (`7ccb9b4` plus the uncommitted state display) | Activate, approve, deactivate, from `/Applications` | Pass, outside the VM procedure. First runs: `unsupportedParentBundleLocation` when run from Xcode; then the status stayed on approval because only the URL filter switch was on. After turning on **Network Extension** under WardAxis Extensions, the app showed **Enabled** and **Activated**. Deactivation: the Network Extension switch turned off, and `systemextensionsctl list` shows the only copy as `[terminated waiting to uninstall on reboot]` |
| 2026-11-26 | macOS VM, `VirtualMac2,1`, macOS 27.2.1, SIP on | Debug (`7ccb9b4` plus the uncommitted state display) | Activate, approve, deactivate, from `/Applications` | Pass. Activate: macOS prompt, then **Open System Settings** → **Network Extension** on; `systemextensionsctl list` shows `[activated enabled]`, no provider process runs, and no configuration is saved. Deactivate: the only copy shows `[terminated waiting to uninstall on reboot]`. Before the run, the new VM was registered in the Developer portal and Xcode's cached development profiles were refreshed |
| 2026-11-26 | iPhone 16 Pro, iOS 27.2.1, unsupervised | Debug (`3106424` plus uncommitted edits to `RootView` and `AlertPresenter`) | Install and launch over USB with `devicectl` | Pass: installed, launched and still running. Settings not yet opened by hand |
| 2026-11-26 | iPad mini (A17 Pro) | — | Supervise with Apple Configurator | Pass after a retry. The first Prepare failed: "Add to Apple School Manager or Apple Business" was on, and the iPad was already set up. Erased and prepared again. About shows "supervised and managed by Agnidia Lab" |
| 2026-11-26 | iPad mini (A17 Pro), iPadOS 27.2.1, unsupervised | Debug (`3106424`) | Install and launch over USB with `devicectl` | Pass: installed, launched and still running. Settings not yet opened by hand |
| 2026-11-26 | iPad mini (A17 Pro), iPadOS 27.2.1, supervised | Debug (`3106424`) | Pair again, turn on Developer Mode, install and launch over USB with `devicectl` | Pass: installed, launched and still running. Settings not yet opened by hand |
| 2026-11-26 | Apple TV 4K (2nd generation), tvOS 27.2.1 | Debug (working tree, installed from Xcode) | Install and launch | Fail: launches, but shows string keys such as `main.tab.home`. Cause: the Ukrainian table translated 11 of 86 keys, and the OS does not fall back to English per key |
| 2026-11-26 | Apple TV 4K (2nd generation), tvOS 27.2.1 | Debug (working tree, complete Ukrainian catalog) | Install and launch | Pass: localized text on every screen checked by the tester |
| 2026-11-26 | MacBook Air (development Mac), macOS 27.2.1 | Debug (`e0ff997`), run from the build folder | Recovery test: truncated, oversize, unknown-schema and stale cache files ([RECOVERY.md](RECOVERY.md#recovery-test)) | Pass: at each launch the app deleted the file and kept running. Leftovers of earlier installs found: the `com.agnidia.wardaxis`, `.safari`, `.mail` and `.lab.mail` containers, the App Group container, and the NetworkFilter row `[terminated waiting to uninstall on reboot]` |
| 2026-12-03 | macOS VM, `VirtualMac2,1`, macOS 27.2.1, SIP on | Debug (`d9ccbc6` plus the uncommitted NET-001 Network Filter tab, #22) | Install with `vm-install-build.sh`; Network Filter tab: turn on, confirm, approve, turn off | First run: fail. **Extension state** stayed **Unknown** and **Turn On** did nothing: the view built its view model during `body`, so every redraw replaced it. After the fix (model created in `.task`): pass. Not installed → confirmation → approval in System Settings → **Enabled** and **Turned on**; **Turn Off** removed the extension |
| 2026-12-04 | macOS VM, `VirtualMac2,1`, macOS 27.2.1, SIP on | Debug (`0474338` plus the uncommitted NET-002 filter configuration, #23) | Install with `scripts/vm/install-build.sh`; steps 4 to 9 with `check-state.sh`, `watch-cpu.sh` and `check-logs.sh` | Pass. Activation → **Enabled**. Filtering confirmation shows once; **Cancel** saves nothing. Confirm and **Allow** → **Configuration On**; Network → Filters lists WardAxis, enabled, not running. Quit and reopen → still **On**. Tab open for 60 s: 0.2% average CPU. Filter set to **Disabled** in System Settings → tab reads **Off**. **Turn Off Network Filter** disabled while the allow prompt is open. **Turn Off** removed the configuration before the extension, which then waits to uninstall on reboot. Filter log holds fixed text only. Found on the way: Terminal needs Full Disk Access for the install script, and the script took the per-app network rules macOS keeps for every app for a WardAxis configuration (both fixed) |
| 2026-12-04 | macOS VM, `VirtualMac2,1`, macOS 27.2.1, SIP on | Debug (`7ae0c55` plus the uncommitted NET-003 content filter provider, #24) | Install with `scripts/vm/install-build.sh`; `run-checks.sh --from 4`, driven from the development Mac with Orca (per-key input, foreground clicks) | Pass. Install: signature, team and embedded extension verified, old build removed. Audit baseline: curl succeeds with no policy. Demo deny policy (script relaunches WardAxis with `-WardAxisDemoFilterPolicy`): curl is dropped, Safari still opens https://example.com. The configuration survives a relaunch; 60 s on the tab: 0.1% average CPU; disabling the filter in System Settings turns the tab Off. Turning filtering on again after a relaunch without the argument restarts the provider on the audit baseline, not the old demo policy (log: "audit baseline, no vendor policy"). **Turn Off Network Filter** removed the configuration, then the extension, which waits to uninstall on reboot; Network → Filters is empty. Filter log holds fixed text and `<private>` only. Skipped: step 9 (no macOS allow prompt appeared, as this build was already allowed). Not covered: inbound flows and flows with a name but no address yet |
| 2026-12-04 | macOS VM, `VirtualMac2,1`, macOS 27.2.1, SIP on | Debug (`cbb866f` plus the uncommitted NET-004 provider lifecycle, #25) | Install with `scripts/vm/install-build.sh`; `run-checks.sh` steps 1 to 12, driven from the development Mac with Orca (per-key input, foreground clicks) | Pass, 20 checks; step 10 (save waits on the prompt) skipped, because macOS had already allowed this build in step 3. Live policy update: with filtering on and the provider on the baseline, relaunching WardAxis with the demo policy and opening **Network Filter** saved the policy without a toggle; curl was dropped, the `nc` control connected, the provider PID stayed 1144, and Safari still opened `https://example.com`. A relaunch without the flag removed the demo document, and the provider logged `Filter policy updated: vendor policy removed, audit baseline` at once. Removal: the approval dialog was closed by a stray Return during the run, but removal went through: `[terminated waiting to uninstall on reboot]`, filters list empty. Logs: 10 filter lines, fixed error names only |
| 2026-12-05 | macOS VM, `VirtualMac2,1`, macOS 27.2.1, SIP on | Debug (`6160f5c` plus the uncommitted NET-005 approval status and recovery, #26) | Install with `scripts/vm/install-build.sh`; `run-checks.sh` steps 1, 2, 12 and 13, driven from the development Mac with Orca (per-key input, clicks in the VM) | Pass, 11 checks. Before approval: **Approval** reads **Waiting for your approval**, with 4 steps and **Open System Settings**. Denial: **Network Extension** turned off in System Settings gives `[activated disabled]`; after a relaunch the tab reads **Installed, not enabled**, and Recovery shows **Not allowed**, the numbered steps and the button, which opens Login Items & Extensions. Turned on again: `[activated enabled]`, Recovery gone. Removal: macOS asks for the password in its own prompt, with no Recovery steps to turn the extension on; afterwards **Restart required** with the 2 restart steps and no button; **Filter Network Traffic** is disabled; `[terminated waiting to uninstall on reboot]`, filters list empty. Logs: no filter lines in the window, check passed. Note: in the **By Category** view, System Settings lists the switch under **Network Extensions** → **WardAxis Network Filter**, not under **WardAxis Extensions** as the steps say. Skipped: steps 3 to 11 (filter configuration, unchanged since #25) |
| 2026-12-05 | macOS VM, `VirtualMac2,1`, macOS 27.2.1, SIP on | Debug (`c5f12e2` plus the uncommitted NET-006 provider diagnostics, #27) | Install with `scripts/vm/install-build.sh`; `run-checks.sh` by the tester; `collect-report.sh` (30 min window) | Partial; accepted as done by the owner. Signature and team verified; activation and approval → `[activated enabled]`. Filtering on → the provider started on the audit baseline. No `Diagnostics channel not opened` line, so the listener opened. Filter turned off and the extension removed → two Diagnostics reads logged `Provider diagnostics unavailable: notRunning`: the stopped provider reads Unavailable, never Running. Filters list empty. Not shown by the report: step 8 (refused policy → Running, every flow denied, last error), the listener surviving off and on, and a successful read (successful reads are not logged). Not covered: a peer rejected by the code-signing requirement, idle connections from an unsigned process, the Mac App Store requirement branch |
| 2026-12-06 | macOS VM, `VirtualMac2,1`, macOS 27.2.1, SIP on | Debug (`4fea8f2` plus the uncommitted NET-016 DNS proxy, #29) | Install with `scripts/vm/install-build.sh`; `run-checks.sh` steps 14 and 15 only (1 to 13 and 16 skipped), driven from the development Mac with Orca | Pass, 8 checks, on the second install. The first install found a defect: on a Mac with no DNS configuration, the tab read **Set by another app or profile**, because `NEDNSProxyManager` returns an empty provider protocol when nothing is saved; fixed in `DNSProxyConfigurationService.read`, then rebuilt and reinstalled. Turn On → confirmation with the consent text → "would like to use a new network extension" → **WardAxis DNS Proxy** switch → **Enabled**, `[activated enabled]`. Routing switch → "Would Like to Filter Network Content" → **Allow** → **On**; Network → Filters lists WardAxis, DNS Proxy, Enabled. `dig` over UDP and TCP answered while the DNSProxy process ran; a non-DNS datagram was logged as `DNS message dropped: malformed.*` and the provider kept its PID. **Turn Off DNS Protection** removed the configuration before the extension: **Not set up**, then `[terminated waiting to uninstall on reboot]`, **Removal finishes after restart**; system DNS answered after removal. The macOS prompt on the routing save was allowed, so the declined-prompt error code stays unknown (ADR 0032 D6) |
