# ADR 0040: Packet tunnel DNS filter on iOS and tvOS

## Status

Accepted on 2026-12-10 (NET-025, #37).

Amended on 2026-12-16 (#38): D7's confirmation dialog is replaced by the consent screen. See [ADR 0041](0041-consent-activation.md) D3.

## Context

tvOS has no content filter, DNS proxy or URL filter. Only an `NEPacketTunnelProvider` can see its lookups. iOS gets the same tunnel as an optional protection next to the URL filter. Until now `PacketTunnel` was a shell that refused `startTunnel` ([ADR 0005](0005-extension-shells.md) D2). The acceptance criterion of NET-025 is: *given an Apple TV with the tunnel on, when a blocked domain is resolved, then the query is blocked*.

| Constraint | Source |
|---|---|
| Packet tunnel apps fall under guideline 5.4: declare the data before use, never sell or share it. App Review needs an organization account | roadmap §1.1, [ADR 0010](0010-app-store-only-distribution.md), ORG-001 (#192) |
| Entitlement value `packet-tunnel-provider` only, on iOS and tvOS | [ADR 0004](0004-network-extension-entitlements.md) D1 |
| Every DNS message is parsed with `WardAxisDNS`, and each error fails closed | [ADR 0031](0031-dns-wire-parsing.md) D4, D5 |
| One decision path for DNS: `DNSQueryDecider`, `DNSAnswerPath`, `DNSPolicyLifecycle` | [ADR 0033](0033-dns-domain-policy.md), [ADR 0035](0035-dns-answer-cache.md) |
| tvOS has no per-app identity in a packet tunnel | [ADR 0016](0016-application-identity-matching.md) |
| The tunnel's encryption must not change the export classification: it filters DNS only and encrypts nothing | [ADR 0014](0014-export-compliance.md) |
| Consent text before the system prompt | [ADR 0013](0013-privacy-disclosures.md) D4 |
| Portable package code stays free of Apple frameworks | [ADR 0034](0034-cross-platform-readiness.md) |

Trust boundaries: TB10 (network flows and NE providers) for the provider, and TB2 (the host app and its embedded components) for the configuration and the app messages. See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| T1: A crafted packet exploits the provider | A local app sends a truncated IPv4 header, a fragment or an IPv6 extension chain to the tunnel's DNS address, to read past the buffer or confuse the parser |
| T2: The tunnel carries traffic it must not see | Wide routes send all device traffic into an extension that only understands DNS, so other traffic is lost or exposed |
| T3: The wrong or a foreign tunnel is enabled | The app's VPN slot names another provider, and the app turns it on |
| T4: Lookups leave the device in an unexpected way | Without a configured resolver the tunnel forwards to a third-party server the user never chose, or loops a query back into itself |
| T5: An old or forged policy replaces the current one | A stale document in the configuration, or a replayed app message, lowers the policy revision |
| T6: The tunnel stops filtering silently | After a reboot or a crash the tunnel stays down and lookups go to the network's resolver unfiltered |
| T7: Unbounded resources | A process floods the DNS address, and the extension's memory or open exchanges grow without limit |
| T8: Lookups leak into logs | A name, an address or a payload is logged and ends up in a sysdiagnose |
| T9: The tunnel turns on without consent | The app starts the VPN before the user read what it sees |

## Decision

### D1: DNS-only routes (T2)

The tunnel's settings carry only the DNS path:

- IPv4 interface `198.18.0.1`, DNS server `198.18.0.2`. IPv6 interface `fd77:6172:6461:1::1`, DNS server `fd77:6172:6461:1::2`.
- `includedRoutes` holds only the DNS server's `/32` and `/128`. No default route, so all other traffic stays on the physical network.
- `NEDNSSettings` names both server addresses with `matchDomains = [""]` and `allowFailover = false`, so every lookup goes to the tunnel and the system does not fall back to another resolver when the tunnel fails. MTU 1500, tunnel remote address `127.0.0.1`.

198.18.0.0/15 is the benchmarking range (RFC 2544) and `fd77:…` is a unique local address. Neither is routed on a normal network. The ULA global ID is fixed, not pseudo-random as RFC 4193 §3.2 asks: the prefix never leaves the device, and a fixed value keeps the addresses the same in every build. `DNSResolverEndpoint` accepts both ranges, so D4 refuses them as an upstream separately.

### D2: Bounded datagram parsing (T1, T7)

`DNSTunnelDatagram` in `WardAxisDNS` parses each packet in portable code. It accepts only:

- IPv4 with IHL ≥ 5, a total length equal to the buffer, no fragment (MF clear, offset 0), protocol UDP and a valid header checksum;
- IPv6 with a payload length equal to the buffer and next header UDP; any extension header is a drop;
- UDP with a length equal to the rest, destination equal to the tunnel's DNS address and port 53, and a valid checksum (zero is a drop on IPv6);
- a packet of at most the MTU. The relay checks the size before it copies the packet. The MTU is smaller than `DNSProxyLimits.maximumQueryLength`, so it is the bound that applies.

It returns the payload as a fresh `[UInt8]` from index 0 ([ADR 0031](0031-dns-wire-parsing.md)). `reply(to:payload:)` builds the answer packet with both checksums. Errors are typed and carry no content. `DNSFuzzEntry.parseTunnelPacket` feeds the parser to libFuzzer. Admission then uses `DNSQueryAdmission`, `DNSExchangeBudget` and `maximumInFlightTotal`, as the DNS proxy does.

TCP to the DNS address is dropped. An answer larger than the MTU allows becomes SERVFAIL, because the tunnel does not fragment.

### D3: One decision path with an unknown application (T5)

`TunnelDNSRelay` follows the macOS UDP relay: `DNSExchangeCheck.query`, `DNSPolicyLifecycle.decision(for: .unknown)`, `DNSAnswerPath.prepare`, `withRetries`, `DNSAnswerPath.complete`, and SERVFAIL when the exchange fails. A blocked query gets NXDOMAIN with EDE 15. No decision (no policy running) drops the query. One difference: with no upstream (D4) the tunnel answers SERVFAIL after `prepare`, where the proxy drops, because a client of the tunnel has no other resolver to try.

The application is always `FlowApplication.unknown`: an app-scoped allow rule never applies, and an app-scoped deny rule applies to every app ([ADR 0016](0016-application-identity-matching.md)).

The UDP and TCP upstream exchange moves from the DNSProxy target into `WardAxisDNSPolicy` (`DNSUpstreamConnection`, behind `#if canImport(Network)`). The caller passes the `NWParameters`, so the DNS proxy keeps its flow metadata on macOS and the tunnel passes plain UDP parameters. The tunnel has its own `DNSAnswerPath`, so its cache is in memory and per process, as in [ADR 0035](0035-dns-answer-cache.md).

### D4: Upstream resolvers (T4)

A policy with `dnsResolvers` sends each allowed query to those resolvers in order ([ADR 0036](0036-upstream-resolver-configuration.md)). Without them, the tunnel uses the network's resolvers:

- `SystemResolverReader` reads them through libresolv (`res_9_ninit`, `res_9_getservers`, `res_9_ndestroy`) before `setTunnelNetworkSettings`.
- `DNSNetworkResolvers.select` keeps only canonical IP literals that pass the `DNSResolverEndpoint` rules, drops the tunnel's own addresses and loopback, and keeps at most 3.
- While the tunnel's DNS settings apply, the system reports only the tunnel's own server, so a plain re-read learns nothing. The list is therefore tied to the underlying interface (the first non-tunnel interface of the path, by name and type). When that interface changes, or the list is empty, the provider sets `reasserting`, applies the settings without DNS, reads again, and re-applies the full settings. A list is never reused on another interface: a re-read with nothing usable leaves it empty.
- The list is cleared before the re-read, so a failed read leaves it empty (SERVFAIL). If the full settings cannot be applied again, the provider cancels the tunnel with an error, and on-demand restarts it; it never stays up without its DNS settings. `DNSResolverRetention` and `DNSResolverReassertion` hold these rules in portable code.
- During that short re-read, lookups go to the network's resolver unfiltered. This is the price of following the network without a fixed resolver; a policy with `dnsResolvers` avoids it.
- An epoch in the cache key keeps answers from different readings apart.
- An empty list answers SERVFAIL. The tunnel never falls back to a fixed public resolver.

The tunnel's own addresses are refused as an upstream both from the network reading and from the policy, so a query cannot loop back into the tunnel. The provider's own sockets do not use the tunnel's routes.

### D5: Policy delivery and last-known-good (T5, T6)

- The app saves the policy document in `providerConfiguration` with `ProviderPolicyConfiguration.dictionary(for:)`.
- At start, `TunnelSession` loads the last decided document from the extension's own container (`Application Support/PacketTunnel/policy.json`, 0600, through `DNSPolicyStore`), then applies the configuration's document, and applies it again after it registers for app messages, so a save that lands during the start is not lost. A replayed or older revision is refused ([ADR 0022](0022-policy-snapshots.md)), so the tunnel keeps the newer one. A configuration with no document removes the policy: the tunnel returns to the audit baseline and deletes the stored file, as the DNS proxy does when its policy is removed ([ADR 0028](0028-filter-policy-updates.md)).
- While it runs, the app sends a new document with `sendProviderMessage`. The system delivers app messages only from the containing app. The message is the raw document of at most 64 KiB (empty means no policy); the reply is one byte, the apply outcome. While the tunnel is not running yet or is busy, the app retries for about 30 s from its own task, as `DNSProxyPolicyClient` does; Turn Off and Remove cancel it. A missed delivery does not fail the save, because the configuration is read at the next start.
- An unreadable or refused policy blocks every query.

### D6: Configuration service and restart (T3, T6)

`PacketTunnelConfigurationService` manages one `NETunnelProviderManager` through `TunnelManagerProtocol`, with `SerialCalls` and `OwnChangeWindow` as the other configuration services.

- The provider identifier comes from the Info.plist key `WAPacketTunnelBundleIdentifier` and must be a direct child of the app's bundle ID. A configuration with another provider is `.foreign`: never edited or enabled, only removable.
- Enabling saves `isEnabled`, `isOnDemandEnabled` and one `NEOnDemandRuleConnect` rule on any interface, so the system restarts the tunnel after a reboot or a crash, then starts it. Disabling turns on-demand off in the same save and stops the tunnel.
- `savePolicy()` never enables the tunnel and writes nothing when the document is unchanged. It keeps the stored on-demand state, so a tunnel that the user turned off in Settings stays off. The tab shows the tunnel as on only when it is enabled and connects on demand.
- An oversize document is refused before any system call.
- On macOS every call fails with `unsupportedPlatform`.

### D7: Consent and the permission prompt (T9)

The DNS Protection tab on iOS and tvOS turns the tunnel on only from its confirmation dialog. The view model holds a one-shot pending confirmation: the request sets it, the confirmation consumes it, and a cancel clears it, so a confirmation without a request does nothing. The dialog shows the [PRIVACY.md](../PRIVACY.md) "Network protection" text (`packetTunnel.confirm.message`) before the system's VPN prompt. NET-026 replaces the dialog with the consent screen.

[ADR 0029](0029-approval-status-recovery.md) D4 planned iOS and tvOS states in `ApprovalState`. As NET-024 did, NET-025 keeps the declined prompt as a service error instead: `NEVPNError.configurationReadWriteFailed` on save maps to `permissionDenied`, and the tab shows the recovery step. `NEVPNError` has no own code for a declined prompt, so this mapping is checked on a device.

### D8: Logs (T8)

The provider logs in the `.tunnel` category, with fixed reason names and counters only. It never logs a name, an address or a payload.

## Alternatives considered

- **Full-tunnel routes with a user-space TCP/IP stack.** It would see every connection, not only DNS. Rejected (T2: the extension would carry all traffic, and the tunnel would need its own TCP stack and encryption analysis under [ADR 0014](0014-export-compliance.md)).
- **A fixed public resolver when the policy names none.** Always reachable. Rejected (T4: every lookup goes to a third party the user did not choose, and the disclosure changes).
- **SERVFAIL when the policy names no resolver.** Strictest. Rejected (the tunnel would break name resolution on every device without a managed policy).
- **The policy file in the App Group, as the URL filter does.** Rejected (T5: the app could change the provider's last decided document without the replay check; the provider's own container keeps it private).
- **Answer TCP to the DNS address with a reset.** Fails faster than a drop. Deferred: it needs TCP header building and does not fix the lost answer.

## Consequences

- tvOS gets its first network protection, and iOS a second one. On iOS the tunnel takes the single VPN slot; another VPN app replaces it.
- `PacketTunnel` links `WardAxisCore`, `WardAxisDNS`, `WardAxisDNSPolicy`, `WardAxisPolicy`, `WardAxisTelemetry` and libresolv through a bridging header.
- Its privacy manifest declares `FileTimestamp` C617.1 for the policy store.
- Open:
  - TCP DNS and answers larger than the MTU fail (D2).
  - Lookups that apps send over DoH, DoT or to a fixed resolver address bypass the tunnel ([ENCRYPTED-DNS.md](../ENCRYPTED-DNS.md)).
  - The tunnel has no diagnostics channel: the [ADR 0030](0030-provider-diagnostics.md) channel is macOS only.
  - The `permissionDenied` mapping and the on-demand restart need a device run (D7).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `DNSTunnelDatagramTests` | Test | IPv4 and IPv6 parse and reply, checksums, every drop of D2 | D1, D2 |
| `DNSFuzzEntry.parseTunnelPacket` | Fuzz | Arbitrary packets never crash the parser | D2 |
| `DNSNetworkResolversTests`, `DNSUpstreamChoiceTests` | Test | Tunnel addresses, loopback and invalid literals refused; cap 3; previous list kept | D4 |
| `PacketTunnelConfigurationServiceTests` | Test | Own provider only, foreign removable only, on-demand rule, oversize and unchanged policy, error mapping | D5, D6, D7 |
| `PacketTunnelViewModelTests` | Test | Only the confirmed dialog enables the tunnel | D7 |
| `AppCoordinatorTests`, `AppTourUITests` `tour-11-dns-protection` | Test | Tab on iOS and tvOS only | D7 |
| `rg 'Log\.' Extensions/PacketTunnel` review | Review | No name, address or payload in a log call | D8 |
| `device-check.sh --suite dns-tunnel` (`DNSTunnelDeviceUITests`) on Apple TV and iPhone | Device | The confirmed enable and the VPN prompt; demo revision 7: `example.net` not found, `example.com` resolves through the tunnel; with the tunnel off `example.net` resolves | D1, D3, D4, D7 |
| Manual device check | Manual | The VPN prompt declined, restart after reboot, a network change while the tunnel runs | D4, D6, D7 |
