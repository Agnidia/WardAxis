# Encrypted DNS: visibility limits (NET-023)

Code state: develop at a61a653 (2026-12-08)

## Scope and summary

This report states what each WardAxis component sees and misses when DNS is encrypted. It covers macOS, iOS/iPadOS and tvOS.

- The macOS DNS proxy sees only plain DNS to port 53. Encrypted DNS that an app or a browser sends itself goes around it.
- The macOS content filter sees each socket flow it is configured to filter ([ADR 0027](adr/0027-content-filter-provider.md)). It does not see the content of an encrypted lookup.
- The filter can deny DoT and DoQ on the default port. It can deny DoH only to known endpoints. Against a hostile app, only a network rule holds, because the host name is the app's claim (ADR 0027 F7).
- Every deny in the filter needs the content filter on.
- No component reads TLS content. TLS interception is out of scope ([THREAT-MODEL.md](THREAT-MODEL.md#out-of-scope)).
- The report records no implementation decision. [Recommendations](#recommendations) lists candidates only.

## Encrypted DNS forms

| Form | Transport and port | Who configures it | Wire signature |
|---|---|---|---|
| DNS over TLS (DoT, [RFC 7858](https://www.rfc-editor.org/rfc/rfc7858)) | TCP 853 by default; the RFC allows other ports | App, system DNS settings, profile | TLS on port 853 on the default port |
| DNS over QUIC (DoQ, [RFC 9250](https://www.rfc-editor.org/rfc/rfc9250)) | UDP 853 by default; pre-RFC drafts used 784 and 8853 | App | QUIC on UDP 853 on the default port |
| DNS over HTTPS (DoH, [RFC 8484](https://www.rfc-editor.org/rfc/rfc8484)) | TCP 443 (HTTP/2) or UDP 443 (HTTP/3) | App, browser, system DNS settings, profile | Indistinguishable from other HTTPS; only the server host or address tells it apart |
| Oblivious DoH (ODoH, [RFC 9230](https://www.rfc-editor.org/rfc/rfc9230), Experimental) | HTTPS to a proxy | App | HTTPS to the proxy; the proxy hides the target resolver |
| iCloud Private Relay | `mask.icloud.com` UDP 443 (QUIC), `mask-h2.icloud.com` TCP 443 | User (iCloud+) | Apple's own relay; carries Safari and some app traffic, not only DNS ([Apple](https://developer.apple.com/support/prepare-your-network-for-icloud-private-relay/)) |
| System encrypted DNS ([`NEDNSSettingsManager`](https://developer.apple.com/documentation/networkextension/nednssettingsmanager), macOS 11, iOS 14 and later) | DoT or DoH | An app with DNS settings, or a profile with payload `com.apple.dnsSettings.managed` | DoT or DoH from the system resolver, not from the app |
| Per-app encrypted resolver ([`NWParameters.PrivacyContext`](https://developer.apple.com/documentation/network/nwparameters/privacycontext) `requireEncryptedNameResolution`, macOS 11, iOS 14) | DoT or DoH | The app itself; no extension and no consent | DoT or DoH, likely from the system resolver (unverified) |
| Discovery of Designated Resolvers (DDR, [RFC 9462](https://www.rfc-editor.org/rfc/rfc9462); macOS 13, iOS 16 and later, unverified) | DoT or DoH, after a plain SVCB query for `_dns.resolver.arpa` ([RFC 9460](https://www.rfc-editor.org/rfc/rfc9460)); the SVCB `port` parameter ([RFC 9461](https://www.rfc-editor.org/rfc/rfc9461)) can name another port | The OS, when the network resolver advertises it | One plain SVCB query on port 53, then encrypted DNS |
| Browser-own resolvers (Firefox TRR, Chrome Secure DNS) | DoH | Browser setting or browser default | HTTPS from the browser process to a resolver host |
| [`NEFilterManager.disableEncryptedDNSSettings`](https://developer.apple.com/documentation/networkextension/nefiltermanager/disableencrypteddnssettings) | — | A property of the filter configuration WardAxis owns ([ADR 0026](adr/0026-filter-configuration.md)) | Can turn off system encrypted DNS settings while the filter is on; OS versions and behavior unverified |

## Visibility per platform

Each row carries one status value:

| Status | Meaning |
|---|---|
| By design | WardAxis code or an ADR makes it so; the cell names it |
| Apple-documented | The system makes it so; the cell links the Apple page |
| Planned scope | Not built; the cell names the roadmap section |
| Unverified | Not settled; the cell names the check in [Unverified points and checks](#unverified-points-and-checks) |

### macOS DNS proxy

The system hands `NEDNSProxyProvider` only DNS to port 53 ([NEDNSProxyProvider](https://developer.apple.com/documentation/networkextension/nednsproxyprovider), [TN3134](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment)). On the WardAxis side, a non-53 flow that arrives is dropped, which fails closed ([ADR 0032](adr/0032-dns-proxy-lifecycle.md) D5). The `dig` lookups of `scripts/vm/run-checks.sh` exercise the port-53 path.

| Form | Sees | Misses | Status |
|---|---|---|---|
| Plain DNS, port 53 | Each query that `mDNSResponder` does not answer from its own cache, and the answer; decides the question and the CNAME targets ([ADR 0033](adr/0033-dns-domain-policy.md)) | SVCB and HTTPS TargetName and address hints ([ADR 0035](adr/0035-dns-answer-cache.md) Consequences) | By design: ADR 0032 D5, ADR 0033, ADR 0035 |
| App DoT, DoQ, DoH, browser-own resolvers | The plain lookup of the resolver's host name (`dns.google`, `mozilla.cloudflare-dns.com`), unless the client uses an IP literal or a bootstrap address. A host deny on those names stops cooperative clients | Every lookup inside the encrypted channel | Apple-documented: NEDNSProxyProvider, TN3134 |
| ODoH | The plain lookup of the proxy's host name | Every lookup through the proxy | Apple-documented: NEDNSProxyProvider |
| Private Relay | Unknown | Unknown | Unverified: Private Relay check |
| System encrypted DNS (`NEDNSSettingsManager`, profile) | Unknown | Unknown | Unverified: system DoH check |
| Per-app encrypted resolver | Unknown | Unknown | Unverified: per-app resolver check |
| DDR auto-upgrade | The plain `_dns.resolver.arpa` SVCB query | Lookups after the upgrade, if the system sends them around the proxy | Unverified: DDR check |
| Name sources outside DNS | Nothing | `/etc/hosts`, mDNS on port 5353, hard-coded addresses, plain DNS to a port other than 53, DNSCrypt | Apple-documented: NEDNSProxyProvider (port 53 only) |

### macOS content filter

The filter sees each socket flow it is configured to filter, its port and `remoteHostname`. The host name is the name the app chose, not a checked one (ADR 0027 F7).

| Form | Sees | Misses | Status |
|---|---|---|---|
| DoT, DoQ on the default port | The flow to port 853 and its host or address | The names looked up | By design: ADR 0027; a ports-only deny ([ADR 0020](adr/0020-transport-port-matching.md)) blocks it while the filter is on |
| DoH, browser-own resolvers, ODoH | The flow to port 443 and its host or address | The names looked up; that the flow is DNS at all | By design: ADR 0027; a known endpoint can be denied by host ([ADR 0017](adr/0017-host-name-matching.md)) or, against a hostile app, by network ([ADR 0018](adr/0018-cidr-network-matching.md)) |
| Private Relay | The flow to the relay | The target and the names | Unverified: Private Relay check |
| System encrypted DNS, DDR | A flow from the system resolver process, if the filter receives it | The names looked up | Unverified: system DoH check |
| Per-app encrypted resolver | Likely a flow attributed to `mDNSResponder`, not to the app, so allow-by-identity advice does not reach it | The names and the requesting app | Unverified: per-app resolver check |

Limits of a deny by host or network:

- A DoH resolver can share CDN addresses with other services. A network rule then also blocks them.
- An app that connects by IP literal has no host name. Only a network rule decides it.
- Encrypted Client Hello hides the server name inside TLS ([roadmap/02-tls-pki.md](../roadmap/02-tls-pki.md)).

### URL filter, macOS and iOS (NET-024)

| Form | Sees | Misses | Status |
|---|---|---|---|
| Any DNS form | URLs that apps request through the system networking stack, independent of how the name was resolved | Apps with their own network stack | Built ([ADR 0038](adr/0038-url-filter.md)); unverified on a device |
| Private Relay | Unknown | Unknown | Unverified: URL filter under Private Relay check |

Safari content blocking (NET-027, [ADR 0042](adr/0042-safari-blocking-rules.md)) matches the URL inside Safari, independent of how the name was resolved. It covers Safari only and is unverified on a device.

The TransparentProxy extension is a shell and is not built. It is out of scope of this report.

### iOS and iPadOS

The URL filter is the iOS default ([ADR 0038](adr/0038-url-filter.md)). The DNS proxy and the content filter work only on supervised or per-app managed devices (roadmap §1.1).

| Form | Sees on an unsupervised device | Misses on an unsupervised device | Status |
|---|---|---|---|
| Plain DNS | Nothing at the DNS level | Every lookup | Planned scope: roadmap §1.1, [§1.4](../roadmap/01-network-security.md#14-optional-dns-security) |
| DoT, DoQ, DoH, browser-own resolvers | Nothing at the DNS level | Every lookup and every flow | Planned scope: roadmap §1.1, §1.4 |
| System encrypted DNS | Nothing | Every lookup | Planned scope: roadmap §1.1, §1.4 |
| URLs | Only what the URL filter sees (above) | Apps with their own network stack | Planned scope: roadmap §1.1, §1.4 |
| Packet tunnel (NET-025) | The same as tvOS (below) | The same as tvOS | Built, [ADR 0040](adr/0040-packet-tunnel-dns-filter.md); Unverified on a device |
| The app's own `NEDNSSettingsManager` (not built) | Nothing on the device; it needs no supervision but points system DNS at a resolver someone runs | Every decision moves to that resolver | Planned scope: roadmap §1.1, §1.4; Unverified: TN3134 check |

### tvOS packet tunnel (NET-025)

| Form | Sees | Misses | Status |
|---|---|---|---|
| Plain DNS over UDP to the DNS server address the tunnel sets | Each query, through DNS-only routes ([ADR 0040](adr/0040-packet-tunnel-dns-filter.md) D1) | Lookups to other addresses; DNS over TCP to the tunnel address is dropped, so an answer that needs TCP fails | Built; Unverified on a device |
| DoH, DoT, DoQ to other addresses | Nothing | Every lookup; the traffic goes around the tunnel | Built: by design, only the DNS server address is routed |
| DoT to a routed address | Nothing: only UDP port 53 is parsed, the rest is dropped | Its content; the lookup fails | Built |
| Another VPN app | Nothing | Everything: only one VPN runs at a time, so it replaces the tunnel | Built: by design of the system |

### Linux and Windows

The agents are placeholders. They are out of scope for this report ([ADR 0034](adr/0034-cross-platform-readiness.md)).

## Other paths around the proxy

VPN coexistence is measured in the VPN compatibility report of [roadmap 01](../roadmap/01-network-security.md#17-integration-test-matrix).

| Path | Effect | Status |
|---|---|---|
| HTTP CONNECT or SOCKS5 with remote resolution, the system proxy or PAC, `ssh -D`, Tor | The name resolves at the remote proxy; the filter sees only the flow to the proxy | Unverified: VM step with `curl --socks5-hostname` to a denied name; read the proxy counters and the filter flow |
| A third-party `NEPacketTunnelProvider` VPN | Lookups can travel inside the tunnel | Unverified: VM step with a VPN whose DNS server is inside the tunnel |
| `NERelayManager` relays (macOS 14, iOS 17, unverified) | Traffic, and possibly lookups, go to a relay | Unverified: VM step with a relay configuration profile |
| Another vendor's DNS proxy or DNS settings configuration | It can replace ours | Unverified: VM step that installs a second DNS proxy and reads our configuration state |
| Local forwarders (`cloudflared`, `dnscrypt-proxy` on loopback) | The proxy sees the app's plain lookup to loopback or not at all; the forwarder sends it encrypted | Unverified: VM step with `dnscrypt-proxy` on `127.0.0.1:53` and a denied name |

## Consequences for policy authors

- A domain rule is advisory against a process that resolves names itself. The process can reach any address under any name (ADR 0027 F7).
- When a policy must hold against a hostile process, allow by application identity or by network.
- Do not equate an IP address with one domain or one process. CDNs, relays and NAT share addresses.
- Without TLS interception, the residual is permanent: DoH to unknown or private endpoints or by IP literal, proxies and tunnels.

## Unverified points and checks

| Point | Check that settles it |
|---|---|
| DDR: does macOS send upgraded lookups around the DNS proxy? | VM step, once without and once with a configured upstream ([ADR 0036](adr/0036-upstream-resolver-configuration.md)): use a resolver that advertises DDR; check whether later lookups reach the proxy and whether port-853 or 443 flows leave `mDNSResponder` |
| System DoH or DoT (`NEDNSSettingsManager`, profile) versus the DNS proxy | VM step: install a `com.apple.dnsSettings.managed` profile; check the proxy's query counters and a denied-name lookup |
| Private Relay versus the proxy and the filter | Device with iCloud+: turn Private Relay on; look up a denied name from Safari and from outside Safari (`dscacheutil -q host`, `curl`); read the proxy counters and the filter attribution |
| Per-app encrypted resolver | VM step: a test app with a privacy context that requires encrypted resolution looks up a denied name; read the proxy counters and the filter attribution |
| `disableEncryptedDNSSettings` | VM step: set it on the filter configuration with a system DoH profile installed; check whether lookups return to plain DNS and the proxy |
| Firefox canary `use-application-dns.net` | VM step: deny the domain in policy, start Firefox with default settings, check for DoH flows to the TRR host |
| Chrome Secure DNS auto-upgrade with the system resolver | VM step: start Chrome with default settings; check whether lookups still reach the proxy |
| URL filter under Private Relay | Device check after NET-024: block a URL with Private Relay on |
| TN3134: which providers run on an unsupervised iPhone | Read TN3134 against the iOS rows; confirm on a device in Phase 5 |
| Does the filter see the proxy's upstream connections, and whom does it attribute them to? | The VM check of [COMPONENTS.md §5](COMPONENTS.md#5-known-limits-and-unverified-points). Prerequisite of every recommendation below |

The browser behavior in this table is documented by the browser vendors. It is unverified on WardAxis.

## Recommendations

No single control closes the gap, and TLS interception is out of scope. The chosen approach is layered, policy-only and macOS first. This report implements none of it. Any built-in answer or system-setting change needs an ADR and consent text (ADR 0032 D3).

| Order | Layer | Issue |
|---|---|---|
| 0 | Prerequisite: does the content filter see the proxy's upstream flows, and whom does it attribute them to? | [#269](https://github.com/Agnidia/WardAxis/issues/269) (NET-030) |
| 1 | Make cooperative clients fall back to plain DNS: one opt-in "Encrypted DNS lockdown" preset of ordinary policy rules at top priority. It combines the port-853, known-DoH, Firefox canary and DDR candidates below. The store stays the only decision path (TB10) | [#270](https://github.com/Agnidia/WardAxis/issues/270) (NET-031) |
| 2 | Against a hostile process: allow by application identity in the content filter. A domain rule is advisory against a process that resolves names itself (ADR 0027 F7) | Policy guidance; see [Consequences for policy authors](#consequences-for-policy-authors) |
| 3 | Upstream integrity: strict DoT from the proxy to the configured resolver. It closes the spoofing gap but adds no visibility | [#271](https://github.com/Agnidia/WardAxis/issues/271) (NET-032) |
| 4 | Changes to system or user-visible settings: `disableEncryptedDNSSettings` and the Private Relay opt-out, each after an ADR with consent text | [#272](https://github.com/Agnidia/WardAxis/issues/272) (NET-033) |
| iOS | The supervised iOS DNS proxy in Phase 5, which keeps decisions on the device | Phase 5 |

The residual stays accepted: DoH to unknown or private endpoints, DoH by IP literal, proxies and tunnels. Layer 2 is the control for it.

Each candidate, with its effect and cost:

| Candidate | Effect and cost |
|---|---|
| Port-853 deny preset | No `transport` (ADR 0020), so it covers TCP DoT and UDP DoQ. Some clients fall back to plain DNS; strict clients fail. An org DoT profile then loses all system DNS (fails closed, an outage), and DoT an administrator set up on purpose breaks. It needs top priority, because a higher-priority allow re-opens it ([ADR 0021](adr/0021-priority-rule-resolution.md)). It has no effect under an audit policy or the audit baseline ([ADR 0023](adr/0023-audit-only-mode.md)). It needs the content filter on: port rules never block a lookup at the proxy (ADR 0033). The proxy tags upstream flows with the app's metadata (`setMetadata` in `Extensions/DNSProxy/DNSUDPFlowRelay.swift` and `DNSTCPFlowRelay.swift`); if the filter sees them, the preset also drops the proxy's own DoT upstream |
| Known-DoH-resolver list | Host rules act at the proxy, on the bootstrap names. Network rules act at the filter and must be scoped to destination port 443 (and 853), or they also drop the proxy's plain upstream (for example the demo `1.1.1.1:53`) |
| DoT or DoH from the proxy to the configured upstream | Closes the ADR 0036 spoofing gap only with a strict profile ([RFC 8310](https://www.rfc-editor.org/rfc/rfc8310)): the policy names an authentication domain name or an SPKI pin per resolver, and a TLS failure is a failed try, never a plain query. The encrypted upstream inherits the retry schedule and SERVFAIL ([ADR 0037](adr/0037-dns-timeout-retry.md) Consequences). It changes ADR 0036, needs a new TLS trust decision, and the filter must exempt the proxy's upstream |
| Firefox canary preset | A policy host-deny preset for `use-application-dns.net`, not a built-in answer: the store is the only decision path (TB10). It affects only Firefox's default DoH, not a user or enterprise setting, and not Chrome ([Mozilla](https://support.mozilla.org/kb/canary-domain-use-application-dns-net)). On managed Macs the reliable control is the browser policies (Firefox `DNSOverHTTPS`, Chrome `DnsOverHttpsMode`) through Phase 5 MDM |
| DDR preset | Deny `*.resolver.arpa`; the wildcard matches `_dns.resolver.arpa` (ADR 0033 D1, D2). With no SVCB answer, the OS does not auto-upgrade |
| Private Relay preset | NXDOMAIN for `mask.icloud.com` and `mask-h2.icloud.com`, Apple's documented network opt-out. The user sees it; it needs consent copy |
| `NEFilterManager.disableEncryptedDNSSettings` | Changes system settings; needs an ADR and consent text |
| iOS DNS control | Prefer the supervised iOS DNS proxy (roadmap §1.4), which keeps decisions on the device. A `com.apple.dnsSettings.managed` profile or the app's `NEDNSSettingsManager` sends every lookup to a remote resolver someone must run: a new trust boundary that conflicts with the on-device scope and [PRIVACY.md](PRIVACY.md). `ProhibitDisablement` needs supervision |

## Sources

| Source | Topic |
|---|---|
| [ADR 0017](adr/0017-host-name-matching.md), [ADR 0018](adr/0018-cidr-network-matching.md), [ADR 0020](adr/0020-transport-port-matching.md), [ADR 0021](adr/0021-priority-rule-resolution.md), [ADR 0023](adr/0023-audit-only-mode.md) | Host, network and port rules, priority, audit mode |
| [ADR 0026](adr/0026-filter-configuration.md), [ADR 0027](adr/0027-content-filter-provider.md) | Filter configuration, content filter, F7 |
| [ADR 0032](adr/0032-dns-proxy-lifecycle.md), [ADR 0033](adr/0033-dns-domain-policy.md), [ADR 0035](adr/0035-dns-answer-cache.md), [ADR 0036](adr/0036-upstream-resolver-configuration.md), [ADR 0037](adr/0037-dns-timeout-retry.md) | DNS proxy, domain policy, cache, upstream, retry |
| [ADR 0034](adr/0034-cross-platform-readiness.md) | Linux and Windows readiness |
| [roadmap/01-network-security.md](../roadmap/01-network-security.md), [roadmap/02-tls-pki.md](../roadmap/02-tls-pki.md) | Platform scope, ECH |
| [THREAT-MODEL.md](THREAT-MODEL.md), [COMPONENTS.md](COMPONENTS.md), [PRIVACY.md](PRIVACY.md) | Scope, known gaps, open checks, privacy |
| [TN3134](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment) | Network Extension provider deployment per platform |
| [NEDNSProxyProvider](https://developer.apple.com/documentation/networkextension/nednsproxyprovider), [NEDNSSettingsManager](https://developer.apple.com/documentation/networkextension/nednssettingsmanager), [NEFilterManager.disableEncryptedDNSSettings](https://developer.apple.com/documentation/networkextension/nefiltermanager/disableencrypteddnssettings), [NWParameters.PrivacyContext](https://developer.apple.com/documentation/network/nwparameters/privacycontext) | Apple APIs |
| [Prepare your network or web server for iCloud Private Relay](https://developer.apple.com/support/prepare-your-network-for-icloud-private-relay/) | Private Relay hosts and network opt-out |
| [Mozilla canary domain](https://support.mozilla.org/kb/canary-domain-use-application-dns-net) | Firefox default DoH |
| [RFC 7858](https://www.rfc-editor.org/rfc/rfc7858), [RFC 8310](https://www.rfc-editor.org/rfc/rfc8310), [RFC 8484](https://www.rfc-editor.org/rfc/rfc8484), [RFC 9230](https://www.rfc-editor.org/rfc/rfc9230), [RFC 9250](https://www.rfc-editor.org/rfc/rfc9250), [RFC 9460](https://www.rfc-editor.org/rfc/rfc9460), [RFC 9461](https://www.rfc-editor.org/rfc/rfc9461), [RFC 9462](https://www.rfc-editor.org/rfc/rfc9462) | DoT, DoT profiles, DoH, ODoH, DoQ, SVCB, SVCB for DNS, DDR |
