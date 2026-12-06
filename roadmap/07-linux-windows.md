# Phase 7 — Linux and Windows

[Roadmap](README.md) | [Previous](06-production-engineering.md)

**Starts:** after v1.0.0 · **Estimate:** not estimated · **Release:** v1.1.0 (milestone; tickets XPL-101 to XPL-305)

**Platforms:** Linux · Windows

**Distribution:** Outside the App Store: signed .deb/.rpm packages, signed MSIX or MSI.

**Goal:** Bring the policy, DNS and flow decisions to Linux and Windows through native agents that reuse the shared Swift packages unchanged ([ADR 0034](../docs/adr/0034-cross-platform-readiness.md)).

## 7.0. Until v1.0.0

| ID | Task | Check |
|---|---|---|
| XPL-001 | Keep every `WardAxis*` package portable: Apple frameworks behind `#if canImport(...)` | `scripts/portable-check.sh` |
| XPL-002 | Keep `Agents/Linux` and `Agents/Windows` building | `scripts/portable-check.sh`, `PullRequest.yml` `windows` job |

## 7.1. Shared core

| ID | Task | Platform |
|---|---|---|
| XPL-101 | Split `WardAxisFilter`: portable decision code and the macOS identity and XPC part | All |
| XPL-102 | Configuration stream transport over SwiftNIO with mutual TLS | Linux, Windows |
| XPL-103 | Secure item store: TPM2 or an owner-only file on Linux, CNG with a TPM key on Windows | Linux, Windows |
| XPL-104 | Owner-only permissions for the configuration cache and the erase marker | Linux, Windows |
| XPL-105 | Filter, Telemetry and Management build and pass tests on Windows | Windows |
| XPL-106 | Log file under the local, non-roaming application data folder (`LOCALAPPDATA`), never the roaming profile | Windows |

## 7.2. Linux agent

| ID | Task |
|---|---|
| XPL-201 | Swift daemon under a hardened systemd unit (`CAP_NET_ADMIN` only) |
| XPL-202 | Flow filter: eBPF cgroup `connect4`/`connect6` hooks fed by the flow decider |
| XPL-203 | DNS: local resolver on `WardAxisDNS` and `DNSQueryDecider`, redirect through systemd-resolved or nftables |
| XPL-204 | Application identity from `/proc/<pid>/exe` and a hash; documented as weaker than code signing |
| XPL-205 | Local IPC over a Unix socket with a `SO_PEERCRED` peer check |

## 7.3. Windows agent

| ID | Task |
|---|---|
| XPL-301 | Swift Windows service |
| XPL-302 | Flow filter: WFP filters at the ALE layers by application ID; a callout driver only if inspection needs it |
| XPL-303 | DNS: local resolver on `WardAxisDNS` with an NRPT rule |
| XPL-304 | Application identity from the image path and its Authenticode signature |
| XPL-305 | Local IPC over a named pipe with an ACL and a client check |

## Acceptance

The VM checks of `scripts/vm/run-checks.sh` have a counterpart on each OS: a denied host is blocked, a denied domain gets NXDOMAIN, and recovery removes every component.
