![Project Logo](logo.png)

# WardAxis
Open-source Apple-platform endpoint, network and AI data loss prevention protection for macOS, iOS/iPadOS and tvOS, distributed through the App Store. The goal is to demonstrate Apple-platform security engineering across network filtering, DLP, SWG, ZTNA, MDM and enterprise deployment. Build the engine first; each milestone must include tests, architecture documentation, a demonstration and measured results.

Plan: [roadmap](roadmap/README.md). How the components work alone and together: [docs/COMPONENTS.md](docs/COMPONENTS.md) ([українською](docs/COMPONENTS.uk.md)). Development rules: [AGENTS.md](AGENTS.md).

## Components

| Component | Platforms | What it does today | Planned |
|---|---|---|---|
| WardAxis app | macOS, iOS, tvOS | SwiftUI app. On macOS it activates and removes the two working system extensions, saves their configurations and policy, and reads the content filter's state over XPC | Network, DNS and DLP screens; enrollment; management agent client |
| NetworkFilter | macOS (system extension) | Content filter: decides every new socket flow against the policy, by application identity from the audit token, host, network, transport and port ([ADR 0027](docs/adr/0027-content-filter-provider.md)) | Verdict reporting to the app; policy from the management server |
| DNSProxy | macOS (system extension) | DNS proxy: parses every query, answers a name that the policy denies with NXDOMAIN, forwards the rest to the resolver the app addressed ([ADR 0032](docs/adr/0032-dns-proxy-lifecycle.md), [ADR 0033](docs/adr/0033-dns-domain-policy.md)) | TTL cache, resolver configuration, DoH/DoT analysis |
| TransparentProxy | macOS (system extension) | Shell: refuses to start | TLS lab proxy (Phase 2) |
| URLFilter | macOS, iOS | Shell: refuses to start | Policy domains as a URL filter, without supervision on iOS |
| PacketTunnel | iOS, tvOS | DNS-only tunnel; blocks denied lookups | DNS filter on iOS and tvOS |
| SafariWebExtension | macOS, iOS | Blocks the policy's domains in Safari with rules compiled from the policy; no host permission ([ADR 0042](docs/adr/0042-safari-blocking-rules.md)); follows a policy change within about a minute ([ADR 0043](docs/adr/0043-safari-rule-updates.md)); reports the served revision, an overflow and a failed install to the app ([ADR 0044](docs/adr/0044-safari-rule-status.md)) | Prompt DLP |
| MailExtension | macOS | Shell: no capabilities | Compose DLP |
| Agent | macOS (login item) | Shell: exits at launch | Sandboxed agent, XPC, policy distribution |
| Linux and Windows agents | Linux, Windows | Placeholders in `Agents/`: link the shared packages and exit with a failure ([ADR 0034](docs/adr/0034-cross-platform-readiness.md)) | Native agents after v1.0.0 ([roadmap phase 7](roadmap/07-linux-windows.md)) |
| Management server | Docker (Linux) | Hummingbird 2 and PostgreSQL. Configuration feed over a WebSocket with mutual TLS ([Server/README.md](Server/README.md)) | Management API v1, signed policies, fleet dashboard |

Shared Swift packages in `Packages/`:

| Package | Content |
|---|---|
| `WardAxisCore` | Versioned schemas, `SchemaCodec`, bounded JSON |
| `WardAxisPolicy` | Policy model, matching, rule resolution, snapshots, audit mode, provider policy loader |
| `WardAxisFilter` | Content filter decision path, audit-token identity, diagnostics XPC channel |
| `WardAxisDNS` | Bounded DNS parser, proxy limits, exchange check, blocked answer; `WardAxisDNSPolicy` for domain decisions |
| `WardAxisTelemetry` | Logging, opt-in telemetry |
| `WardAxisManagement` | Server endpoint, configuration feed, client identity, Keychain storage |
| `WardAxisManagementAPI` | OpenAPI contract and generated client and server code |

Every package builds and passes its tests on Linux; Core, Policy and DNS also build on Windows. `scripts/portable-check.sh` keeps them portable ([ADR 0034](docs/adr/0034-cross-platform-readiness.md)).

Every shell fails closed until its phase gives it real logic ([ADR 0005](docs/adr/0005-extension-shells.md)). EndpointSecurity is a lab-only track and never ships ([ADR 0009](docs/adr/0009-endpoint-security-lab-only.md)).

## Status

Status on 2026-12-06, from the GitHub milestones. "In progress" is work on a branch that is not merged yet.

### By phase

| Phase | Release | Done | In progress | Planned | State |
|---|---|---:|---:|---:|---|
| 0. Preparation | v0.0.1 | 12 | 0 | 0 | Complete. The CI workflow exists and stays off until after v1.0.0 ([ADR 0007](docs/adr/0007-pull-request-ci.md)) |
| 1. Network security | v0.1.0 | 21 | 0 | 14 | Current phase |
| 2. TLS and PKI | v0.2.0 | 0 | 0 | 23 | Planned |
| 3. Secure IPC and EDR lab track | v0.3.0 | 0 | 0 | 31 | Planned |
| 4. AI data protection | v0.4.0 | 0 | 0 | 29 | Planned |
| 5. Enterprise management | v0.5.0 | 0 | 0 | 24 | Planned |
| 6. Production engineering | v1.0.0 | 0 | 0 | 40 | Planned |
| 7. Linux and Windows | v1.1.0 | 0 | 0 | 16 | Planned after v1.0.0. Placeholders and portable packages in place ([phase 7](roadmap/07-linux-windows.md)) |

### Phase 1 in detail

| Area | Task | State |
|---|---|---|
| Policy engine | NET-007 policy models · NET-008 application identity · NET-009 domain matching · NET-010 CIDR · NET-011 transport and port · NET-012 rule resolution · NET-013 snapshots · NET-014 audit mode · NET-015 decision explanations | Done |
| Policy engine | Refuse host wildcards over a public suffix (#220) | Planned |
| Content filter (macOS) | NET-001 system extension lifecycle · NET-002 filter configuration · NET-003 filter provider · NET-004 provider lifecycle · NET-005 approval and recovery · NET-006 diagnostics | Done |
| DNS (macOS) | NET-016 DNS proxy lifecycle · NET-017 DNS parsing · NET-018 domain policy evaluation | Done |
| DNS (macOS) | NET-019 TTL cache · NET-020 IPv4/IPv6 resolution · NET-021 upstream resolver · NET-022 timeout and retry · NET-023 DoH/DoT analysis | Planned |
| URL filter (macOS, iOS) | NET-024 | Planned |
| Packet tunnel (iOS, tvOS) | NET-025 DNS filter | Built |
| App | NET-026 consent and activation flow | Built |
| App | Network UI screens | Planned |
| Safari | NET-027 rule compilation | Done |
| Safari | NET-028 rule updates | Done; VM check with Safari closed open |
| Safari | NET-029 rule-count limits | Built; VM and device checks open |
| Testing | Network integration test matrix | Planned |
| Portability | Shared packages portable to Linux and Windows, agent placeholders, Linux and Windows CI jobs | Done |

### By component

| Component | Done | Planned |
|---|---|---|
| App (macOS) | Network Filter and DNS Protection tabs: consent, activation, approval state, configuration, removal; diagnostics screen; Decisions tab with demo events | Network activity, rules and DNS screens; live decision events; enrollment |
| App (iOS, tvOS) | Common tabs, settings, logs | URL filter and tunnel activation; tvOS protection status |
| NetworkFilter | Flow decisions, audit mode, live policy updates, diagnostics over XPC | Verdict reporting; policy over IPC from the agent |
| DNSProxy | Bounded pass-through, domain policy with NXDOMAIN | Cache, resolver configuration, answer checks for CNAME chains |
| Policy engine | Every NET-007 to NET-015 task | Public-suffix wildcard check; signed policies (Phase 5) |
| Management server | Configuration feed with mutual TLS, health check, OpenAPI contract | Management API v1, enrollment, signed policies, dashboard |
| SafariWebExtension | Block rules from the policy, updated after a policy change; status and overflow report | Prompt DLP |
| TransparentProxy, Mail, Agent | Fail-closed shells with entitlements and privacy manifests | Phases 1 to 5 |
| Linux and Windows agents | Fail-closed placeholders; shared packages tested on Linux | Native agents after v1.0.0 |
| Security documentation | Threat model, 34 ADRs, privacy, recovery, test devices | STRIDE model and security tests (Phase 6) |

## License

WardAxis is licensed under the [Apache License, Version 2.0](LICENSE). Copyright © 2026 Agnidia.
