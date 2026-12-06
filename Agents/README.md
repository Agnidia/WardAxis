# Agents for Linux and Windows

Placeholders for the agents planned after v1.0.0 ([ADR 0034](../docs/adr/0034-cross-platform-readiness.md), [roadmap phase 7](../roadmap/07-linux-windows.md)). Each one links the shared `WardAxis*` packages and exits with a failure: it enforces nothing yet.

| Folder | OS | Links today | Planned enforcement | Status |
|---|---|---|---|---|
| `Linux/` | Linux (glibc, x86_64 and arm64) | Core, Policy, DNS, DNS policy, Filter, Telemetry, Management | eBPF cgroup socket hooks, local DNS resolver, systemd unit | Placeholder, exits with status 69 |
| `Windows/` | Windows 11, Windows Server 2025 | Core, Policy, DNS, DNS policy | WFP filters, local DNS resolver with NRPT, Windows service | Placeholder, exits with status 1 |

Neither package is part of the Xcode project or of any App Store archive.

## Checks

```bash
# Linux, in Docker: every portable package's tests and the Linux agent build
scripts/portable-check.sh

# Windows, with the Swift 6.4 toolchain
swift build --force-resolved-versions --package-path Agents/Windows
```
