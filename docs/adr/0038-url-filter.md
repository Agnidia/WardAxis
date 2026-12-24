# ADR 0038: URL filter on macOS and iOS

## Status

Accepted on 2026-12-09 (NET-024, #36). Roadmap ID: ADR-019 (URL filter versus content filter per platform), in part. Amended on 2026-12-24 (#41): the PIR address moves to `NSPIRConfiguration` (D4), and the app sets the URL parsing rules on OS 27 (D1).

## Context

NET-024 must block the policy's domains on an unsupervised iPhone, and on macOS, with the URL filter of iOS 26 and macOS 26 (`NEURLFilterManager`, `NEURLFilterControlProvider`). The shell of [ADR 0005](0005-extension-shells.md) refuses to start. The acceptance criterion is: *given an unsupervised iPhone, when a policy domain is opened, then the request is blocked*.

The URL filter decides in two steps, and neither step runs WardAxis code on the request path:

1. The system checks the URL against a Bloom filter (the *prefilter*) that the control provider returns from `fetchPrefilter(existingPrefilterTag:)`. A miss allows the request.
2. On a possible match, the system asks a Private Information Retrieval (PIR) server, with homomorphic encryption, whether the URL is in its keyword database. The server never learns the URL. A hit denies the request.

So a URL is denied only when the prefilter **and** the PIR database both hold it.

| Constraint | Source |
|---|---|
| `setConfiguration` requires `pirServerURL`, `pirAuthenticationToken` and `controlProviderBundleIdentifier`; the Privacy Pass issuer is optional | `NEURLFilterManager` (iOS 26 SDK) |
| The prefilter is a Bloom filter built with 32-bit FNV-1a and 32-bit MurmurHash3, with double hashing | `NEURLFilterPrefilter` documentation; Apple sample "Filtering traffic by URL", `SwiftBloomFilter` |
| The system enumerates sub-URLs without the scheme: every parent domain of the host, with and without port, path and query. Neither the prefilter nor PIR supports wildcards | `NEURLFilterManager` documentation |
| `urlParsingConfiguration` exists only from iOS 27 and macOS 27; the deployment target is 26. Its documentation has both hierarchies on by default, but a configuration that sets nothing has them off (system log, iPadOS 27.3.1) | iOS 27 SDK; `Configurations/base.xcconfig` |
| The minimum prefilter fetch interval in Apple's sample is 45 minutes | Apple sample, `Configuration.minPrefetchFetchFrequency` |
| The PIR server is Apple's open source `pir-service-example` with a database built by `PIRProcessDatabase` (`swift-homomorphic-encryption`) | Apple sample "Setting up a PIR server for URL filtering" |
| An application-scoped deny rule denies on a provider with no identity, and an allow rule never applies | [ADR 0016](0016-application-identity-matching.md) |
| Host names match in one canonical form; `*.x` covers subdomains, never the apex | [ADR 0017](0017-host-name-matching.md) |
| An audit policy or rule never changes traffic | [ADR 0023](0023-audit-only-mode.md) |
| Every `WardAxis*` package stays portable to Linux, and `WardAxisPolicy` also to Windows | [ADR 0034](0034-cross-platform-readiness.md) |
| Remote server packages are limited to the approved, pinned set | `Server/Package.swift`, [ADR 0001](0001-swift-server-stack.md) |

Trust boundaries: TB2 (the app and the URLFilter extension share the policy document through the App Group), TB10 (URLs), and the new TB15 (the system URL filter and the PIR server). See [THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries).

| Threat | Example |
|---|---|
| U1: The prefilter and the PIR database disagree, so a deny is lost | The app compiles `ads.example` but the server's tool lowercases differently; the PIR lookup misses and the request is allowed |
| U2: Fail open on the policy document | A truncated or hostile `policy.json` in the App Group container makes the extension return an empty prefilter |
| U3: Fail open on the PIR server | The server is down or unreachable; possible matches are allowed |
| U4: Over-blocking | A deny on `example.com` also blocks `docs.example.com`, which the policy allows |
| U5: The URL leaks | The extension or the server logs the URL or the keyword that matched |
| U6: The PIR token is abused or leaks | A token in the repository lets anyone query the server; a token in a log is replayed |
| U7: Unbounded work in the extension | A policy of 256 rules × 64 hosts makes the extension allocate without a bound, and the system kills it |
| U8: A stale deny outlives the policy | A removed rule keeps blocking because the PIR answer is cached on the device |

## Decision

### D1: One compiler for both sides (U1, U4)

`URLFilterKeywords.compile(_:)` in `WardAxisPolicy` turns one `SecurityPolicy` into the keyword set. The extension builds the prefilter from it, and the server tool builds the PIR database from it. So both sides take the same bytes from the same code.

| Policy element | Keywords |
|---|---|
| `mode: audit` | None (ADR 0023) |
| A rule that is disabled, `audit: true` or `action: allow` | None |
| An enabled, enforcing `deny` rule with `destinationHosts` | Each host pattern, `*.` removed: `ads.example` and `*.ads.example` both give `ads.example` |
| Any other criterion of that rule (application, transport, ports, networks) | Ignored. The URL filter cannot evaluate it, so it is unknown, and an unknown criterion fails closed by action on a deny (ADR 0016 D3, ADR 0020) |
| A `deny` rule without `destinationHosts` | None; counted in `skippedRuleCount` |
| `defaultAction: deny` | Not expressible; `defaultDenyNotExpressible` is set |

The result is sorted, without duplicates, ASCII, already canonical (policy hosts are lowercase punycode, ADR 0017). It also carries `skippedRuleCount` and `defaultDenyNotExpressible`, for the app's log and screen.

The URL filter of OS 26 enumerates the host hierarchy and has no allow list. So the filter **widens** a deny (U4):

| Policy | Filter blocks |
|---|---|
| `ads.example` (exact) | `ads.example` and every subdomain |
| `*.ads.example` (subdomains only) | Also the apex `ads.example` |
| Deny `*.example` with a higher-priority allow `docs.example` | `docs.example` too |

Widening is the fail-closed direction. The alternative, a narrower filter, would let a denied name through.

**OS 27 needs the parsing rules set.** With nothing set, iPadOS 27.3.1 logs the domain and the path hierarchy as off, and in a device probe the filter blocked `blocked.wardaxis.test` and let `sub.blocked.wardaxis.test` through: fail open. So on OS 27 every save sets `ParsingConfiguration.hostHierarchy`:

| Option | Value | Why |
|---|---|---|
| `domain.enumerateHierarchy` | `true` | The table above holds again |
| `path.enumerateHierarchy` | `true` | The keywords are bare hosts, so a URL with a path must also be looked up as its host |
| `domain.stripWWW` | `false` (the system uses `true`) | With `www.` removed from the URL, the keyword `www.ads.example` can never match. The hierarchy still covers `www.` under a denied host |

A configuration saved on OS 26 has no rules after an update to OS 27. `savePolicy()` therefore saves an enabled own configuration again when its rules are weaker. Until the user opens the URL Filter tab, that filter lets subdomains pass.

### D2: The prefilter (U1, U7)

`URLFilterPrefilter` in `WardAxisPolicy` is a Bloom filter over the UTF-8 keywords, byte-compatible with Apple's `SwiftBloomFilter`:

| Parameter | Value |
|---|---|
| Hashes | FNV-1a 32 (offset `0x811c9dc5`, prime `0x01000193`) and MurmurHash3 x86_32 with the seed |
| Index *i* of *k* | `(fnv &+ i &* murmur) % bitCount`, in `UInt32` |
| Bit order | Bit `index % 8` of byte `index / 8`, least significant bit first |
| Size | `bitCount = ceil(-n·ln(p) / ln(2)²)`, `hashCount = ceil(bitCount/n · ln 2)`, `p = 0.001` |
| Seed | The FNV-1a 32 of the sorted keywords joined by `\n`: the same policy always gives the same bytes |
| Tag | `v1-` + the FNV-1a 64 of the bit array, in hex, + `-` + `bitCount` |
| No keyword | 8 bits, 1 hash, all zero: nothing matches |

Bounds: at most `PolicyLimits.maximumRuleCount × maximumHostsPerRule` = 16,384 keywords of at most 253 bytes, so at most 235,563 bits (29,446 bytes). Above 16,384 keywords, or for an empty or over-long keyword, `URLFilterPrefilter(keywords:)` returns `nil` and the extension refuses the policy (D3). The extension passes the bits as `.temporaryFilepath`, written under a fresh name in its own temporary directory, as Apple recommends. Each fetch that builds a new prefilter deletes all but the two newest files, so a file the system may still read is never removed under it.

The tag is a change detector, not a security control: a collision only skips one refetch until the next interval.

### D3: The extension reads the policy from the App Group (U2, U5, U7)

The app writes the policy document to `URLFilter/policy.json` in the App Group container, atomically (`rename(2)`, so a reader never sees the file missing), with `0600`. It never writes a document that the compiler refuses, and it deletes the file only when it removes the configuration, or finds none saved when the user removes it. It then leaves an empty `withdrawn` marker for the Safari extension; the URL filter ignores it ([ADR 0043](0043-safari-rule-updates.md) D3). `URLFilterPolicyStore` (app side, `Source/Shared/Services/URLFilterConfiguration/`) writes it; the extension reads it. `NEURLFilterManager` has no provider configuration, so the App Group is the only channel.

`fetchPrefilter(existingPrefilterTag:)` never throws for a document it refuses. On iOS 27.2.1 a throw is a plugin failure: the system stops the session, deletes the prefilter it held and restarts the extension, which refuses again. The filter then loops between starting and stopped, and requests fail closed (device check, 2026-12-09). A throw is therefore a denial of service that any App Group member could trigger by writing an old revision. The extension instead keeps a private copy of the last accepted policy in its own container, never the App Group, and serves that copy:

| File in the App Group | Result |
|---|---|
| Accepted: valid, and a revision above the accepted one (or the first policy, or the same revision with the same keywords) | The prefilter of D1 and D2, `nil` when its tag equals `existingPrefilterTag`. The revision, tag and document are stored first. When they cannot be stored, the previous accepted policy is served; with none, the document is served without a record |
| Absent, and no policy was ever accepted | The empty prefilter of D2: nothing is blocked (the same "no policy, no block" start as the audit baseline, ADR 0027 D2) |
| Absent after a policy was accepted; not a regular file (symbolic link, FIFO); larger than `SchemaLimits.maximumDocumentSize`; unreadable; refused by `SchemaCodec` or by snapshot validation; a revision below the accepted one, or the same revision with other keywords (as ADR 0022 refuses a replay) | Refused, with a fixed reason in the log. The accepted policy stays in force: `nil` when the system holds its tag, otherwise its prefilter rebuilt from the private copy. Deleting or replacing the file is not a way to stop or weaken the filter |
| Any refused case before a policy was accepted | The empty prefilter |

The private record has four other states:

| Private record | Result |
|---|---|
| Holds a revision and tag but no document that this build can rebuild (the format before this change, or a compiler, limit or schema change) | The revision stays the floor: a document at or above it is adopted and the record rewritten; a lower or refused one is not. The system's prefilter is kept (`nil`); with none, the provider throws |
| Cannot be read for a transient reason (`EACCES`, `EPERM`, `EMFILE`, `ENFILE`, `EIO`, for example before first unlock) | No document is adopted and the record is never overwritten. The system's prefilter is kept; with none, the provider throws |
| Damaged (does not decode) | A valid App Group document is adopted and replaces it: the record is written only by the extension, so this is a local fault, not an attacker path. With no valid document, the system's prefilter is kept; with none, the provider throws |
| The prefilter file cannot be written | The prefilter is handed over in memory (`smallFilter`, at most 29,446 bytes) |

The provider throws only when it has no policy to serve and the system holds no prefilter. That is a fail-closed stop, and it cannot be reached from the App Group alone once a usable record exists.

The private copy is read like the App Group file (no link, regular file, size bound) and validated again on each use.

The file is opened once without following a symbolic link and without blocking, and its type and size are read from that descriptor, so it cannot be swapped between the check and the read. The app's store reads it back the same way.

The App Group is shared by every WardAxis bundle, so another member can write `policy.json` (TB2, X2 on macOS). The revision rule stops a downgrade and a replay. A member that writes a valid policy with a higher revision is still accepted: only a signed policy closes that (roadmap ADR-011, Phase 5).

The size is checked on the file's attributes before the read, and the read itself is bounded. The extension logs fixed reasons and counts only; never a host, keyword, URL or document byte.

### D4: The app configures the filter (U3, U6, U8)

`URLFilterConfigurationService` (protocol, implementation and mock; `AppContainer.urlFilterConfiguration`) drives `NEURLFilterManager.shared` through the seam `URLFilterManagerProtocol`, the same pattern as `DNSProxyPreferencesProtocol`.

| Setting | Value | Why |
|---|---|---|
| `controlProviderBundleIdentifier` | `URL_FILTER_BUNDLE_ID` from Info.plist | Own extension only |
| `pirServerURL` | `URL_FILTER_PIR_SERVER_URL` from xcconfig through `NSPIRConfiguration` → `PIRServerURL` in Info.plist; `https` only in Release; a host and an optional port, no path | U6: no plain-text token on the network in a shipped build |
| `pirAuthenticationToken` | `URL_FILTER_PIR_TOKEN` from xcconfig through Info.plist | Empty is refused before any system call (`pirNotConfigured`) |
| `pirPrivacyPassIssuerURL` | The same URL as `pirServerURL` | The pinned `PIRService` authenticates every PIR request with a Privacy Pass token and serves its own issuer; the bearer token only gates issuance (D5) |
| `shouldFailClosed` | `true` | U3: a possible match is denied when the PIR server cannot answer |
| `prefilterFetchInterval` | 2,700 s (45 min) | The lowest value Apple's sample offers |
| `urlParsingConfiguration` (OS 27) | `ParsingConfiguration.hostHierarchy` | A deny covers subdomains and paths (D1) |

From iOS and macOS 27.3 the system starts a URL filter only when the app's Info.plist declares the PIR addresses in `NSPIRConfiguration`, and it rejects a runtime value that differs ([Apple's PIR service guide](https://github.com/apple/pir-service-example/blob/main/Sources/PIRService/PIRService.docc/Onboarding.md)). Without the dictionary, `NEPIRChecker` fails with `NEMembershipCheckerErrorDomain` code 4 before any request, and the app sees `internalError` (10). `URLFilterPIRSettings` reads the address from that dictionary, so the declared and the runtime address have one source and cannot differ. Both keys take the same build setting. A path is refused, because the system allows only a host.

The token is not a secret in the Keychain sense: it ships inside every app bundle and only lets a device ask the issuer for Privacy Pass tokens. The PIR server then sees an unlinkable token per request, not the bearer token. It is still kept out of the repository: `URL_FILTER_PIR_TOKEN` is empty in the committed xcconfig and set in the untracked `Configurations/local.xcconfig`, which `base.xcconfig` includes optionally (`#include?`). The app never logs it.

On a policy change (`savePolicy()`, called at tab load like the other services), the app writes the document, then calls `resetPIRCache()` (U8). The extension serves the new prefilter at its next fetch, at most 45 minutes later. A configuration save does not force a fetch, so the app does not toggle the filter to get one: a toggle would drop protection for that moment and may ask the user again.

A configuration that names another control provider is foreign: the app shows it and only removes it, as in ADR 0026 D2.

The tab reads the status without reloading the preferences. Each `loadFromPreferences()` resets `status` to `invalid` until the system posts `NEURLFilterStatusDidChange`, so a reload per read would show `invalid` for a running filter. Configuration notifications that the app's own call caused are dropped, as for the other services. Status notifications are always handled, with a status-only read: that read posts no notification, so it cannot loop. The tab shows the status the system reports and derives nothing. On the unsupervised iPhone (iOS 27.2.1) it reads `running`. The supervised iPad (iPadOS 27.2.1) reports `starting` for a filter that blocks, because the session's internal state stays "starting" after the session manager logs "connected" (device checks, 2026-12-09).

### D5: The PIR server (TB15; U1, U5, U6)

`Server/PIR/` builds one container image:

| Step | What |
|---|---|
| Keywords | `URLFilterDatabase` (an executable target in `Server/`, depending on `WardAxisPolicy` only) reads a policy document (bounded, `SchemaCodec`, snapshot validation), runs D1 and writes `input.txtpb`: one row per keyword, value `1`. It refuses a document it cannot accept, so the image build fails |
| Database | `PIRProcessDatabase` from `swift-homomorphic-encryption` at revision `a791290fea39e0e3e5bf461ac2caeeda660d4916` (`release/1.1`, the revision `pir-service-example` resolves) |
| Service | `PIRService` from `pir-service-example` at revision `00d107f46d587a889f0d5555034c02b8a71e2bdb`, built with its own `Package.resolved` and `--force-resolved-versions` |
| Use case | `<APP_BUNDLE_ID>.url.filtering`, from `PIR_USE_CASE` |
| Token | `PIR_AUTH_TOKEN` from the environment, written into `service-config.json` (`{"tokens": […], "usecases": […]}`, the format of the pinned revision) with mode `0600` at start by the entry point; the start fails when it is empty, shorter than 16 characters or outside `A-Za-z0-9._~+/=-`. Never in the image. Compose passes it with `${PIR_AUTH_TOKEN:-}`, because `:?` would break the default stack, which does not use the `pir` profile |
| User | A non-root system user, as `Server/Dockerfile` |

The PIR service is a separate process and port (`8081`), not a route of the management server. Its client is the system URL filter, which presents a bearer token and no client certificate, so it cannot sit behind the mTLS listener of TB4. It runs without TLS for local development only; a deployment puts it behind a TLS terminator, and the Release app refuses a non-`https` URL (D4).

`pir-service-example` and `swift-homomorphic-encryption` are built from source at pinned revisions inside the image. They do not join the `Server/Package.swift` dependency set.

The PIR database changes only when the image is rebuilt from a new policy file. A policy change therefore needs both the app (prefilter) and a server rebuild (PIR). Until both carry a new deny, it is not enforced (U1); a removed deny stops at the first side that drops it.

## Alternatives considered

- **Prefilter only, with a PIR server that answers "deny" to everything.** No database to keep in step. Rejected (U4): every Bloom false positive (0.1 %) would be blocked, and the PIR protocol answers per keyword, so a fixed answer still needs a database.
- **PIR inside the management server.** One process. Rejected (TB4, ADR 0001): the system client has no client certificate, and the HE packages would join the approved dependency set of the mTLS server.
- **Turn off the host hierarchy with `urlParsingConfiguration`, so exact rules stay exact.** Rejected: `*.ads.example` compiles to the apex keyword, so without the hierarchy it would miss every subdomain (fail open).
- **Toggle the filter on each policy change, to fetch the prefilter at once.** Rejected (U3): it opens a window with no filter and may prompt the user again.
- **Hand-written PIR protocol.** Rejected: homomorphic encryption is not code to reimplement for a demo of a system API.

## Consequences

- iOS gets its first network protection without supervision. The Network Filter tab stays macOS only (ADR 0025 D1); a new **URL Filter** tab appears on macOS and iOS.
- A default-deny policy is not enforced by the URL filter: everything not listed is allowed. The app reports `defaultDenyNotExpressible`. Listed in [THREAT-MODEL.md](../THREAT-MODEL.md#known-gaps).
- IP-literal URLs and network rules are not filtered (no keyword); the content filter covers them on macOS.
- The PIR database is static per image. Live server-side policy delivery waits for Phase 5 (management policy feed).
- Per-device bearer tokens and an issuer separate from the PIR server are a Phase 5 item.
- The acceptance check needs the PIR server reachable from the iPhone: on the LAN for development (`http://<Mac IP>:8081`, Debug only).
- The status line can read "Starting" while the filter blocks, as on the supervised iPad, which never reports `running` (D4). It is the system's report; the block itself is the proof.

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `URLFilterKeywordsTests` (`WardAxisPolicy`) | Test | Audit, disabled, allow and no-host rules give no keyword; `*.` stripped; sorted, unique; skipped count; default deny flag; bound at 16,384 | D1 |
| `URLFilterPrefilterTests` (`WardAxisPolicy`) | Test | FNV-1a and MurmurHash3 against published vectors and Apple's sample tests; bit order; sizing; determinism of seed and tag; empty set; every keyword is a member | D2 |
| `URLFilterPolicyReaderTests`, `URLFilterAcceptedPolicyTests` (`WardAxisPolicy`) | Test | Absent before and after an accepted policy, oversize, growth after the check, symbolic link, FIFO, malformed, wrong schema, invalid policy, stale and replayed revision: each serves the accepted copy, byte-equal to the prefilter built at accept time, or the empty prefilter before any accept, and never throws; a record that cannot be stored keeps the previous policy; a tampered or oversize private copy is refused, and with no valid document the provider throws; unchanged tag gives `nil` | D3 |
| `URLFilterConfigurationServiceTests` (`UnitTests`) | Test | Empty token or bad URL refused before the system call; Release scheme rule; fail closed set; foreign provider only removable; policy write then cache reset | D4 |
| `URLFilterDatabaseTests` (`Server`) | Test | Text proto escaping, one row per keyword, a refused document fails | D5 |
| `scripts/portable-check.sh` | Script | `WardAxisPolicy` builds and passes its tests on Linux. Windows is not checked by a script | D1, D2 |
| `URLFilterPIRSettingsTests` (`UnitTests`) | Test | Address and token rules; a path refused; the built Info.plist has `NSPIRConfiguration` with two equal addresses; a dictionary of another shape is not configured | D4 |
| `URLFilterDeviceUITests` (`device-check.sh --suite url-filter`) | Test, device | A subdomain, a deeper subdomain with a path, a path and `www.` of the denied host are blocked; `notblocked.wardaxis.test` is not | D1 |
| `URLFilterConfigurationServiceTests`, parsing rules | Test | Each weaker rule is noticed; an enabled own configuration is repaired once; a disabled or foreign one is not touched | D1, D4 |
| Device check: an unsupervised iPhone opens `https://blocked.wardaxis.test` with the Debug demo policy and the LAN PIR server | Manual | Acceptance criterion | D1–D5 |
