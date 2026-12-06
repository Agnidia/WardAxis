# ADR 0034: Keep the shared packages portable to Linux and Windows

## Status

Accepted on 2026-12-06.

## Context

Linux and Windows agents come after v1.0.0. They must reuse the decision code that the Apple build already tests (policy, DNS, flow decisions, schemas), not a second copy. Until then, every change from v0.1.0 to v1.0.0 must keep that code portable, or the later port starts with a rewrite.

| Constraint | Source |
|---|---|
| The shipped product stays App Store only until v1.0.0 | [roadmap](../../roadmap/README.md), [ADR 0010](0010-app-store-only-distribution.md) |
| Shared logic lives in `WardAxis*` packages | `AGENTS.md` |
| Untrusted input is parsed only in memory-safe code with byte and count budgets | [ADR 0031](0031-dns-wire-parsing.md), [ADR 0015](0015-policy-schema.md) |
| Swift 6.4 ships for Linux and Windows | swift.org toolchains, `swift:6.4-noble` image |

Trust boundary: no new boundary now. The future agents add a privileged service, local IPC and OS secret stores; [THREAT-MODEL.md](../THREAT-MODEL.md#out-of-scope) lists them as out of scope until their phase starts.

| Threat | Example |
|---|---|
| T1: Divergent decision code | A Linux rewrite of host matching accepts a name that the Apple build denies |
| T2: Memory-unsafe parser | A DNS parser ported to C++ overreads a crafted compression pointer |
| T3: Weaker fallbacks off Apple | Without `os.Logger` private redaction, a private message reaches standard error in clear |
| T4: A placeholder that looks protective | A service manager reports the agent as running while it enforces nothing |

## Decision

### D1: One Swift core for every platform (T1, T2)

`WardAxisCore`, `WardAxisPolicy`, `WardAxisDNS` (both products), `WardAxisFilter`, `WardAxisTelemetry`, `WardAxisManagement` and `WardAxisManagementAPI` stay Swift and build and pass their tests on Linux. C or C++ is allowed only where the OS demands it: a Windows WFP callout driver and Linux eBPF programs. A non-Swift host calls the core through a small C interface with length-checked buffers.

### D2: Apple frameworks behind a compile-time guard (T1, T3)

Code that needs an Apple framework sits behind `#if canImport(<Framework>)`, or `#if canImport(Darwin)` for Darwin-only system calls. The protocol it implements stays unguarded, so a later port adds an implementation, not a new seam:

| Apple-only implementation | Portable seam |
|---|---|
| `KeychainItemStore`, `KeychainClientIdentityProvider` | `SecureItemStoreProtocol`, `ClientIdentityProvider` |
| `URLSessionWebSocketTransport` (client-certificate challenges need Security) | `ConfigurationStreamTransport` |
| `os.Logger` in `ConsoleSink` | `ConsoleSink` writes to standard error elsewhere |

Off Apple platforms, a private message is redacted in every build, DEBUG included, on standard error (`ConsoleSink`) and in the log file (`Log.fileMessage`), because `swift build` defaults to DEBUG and a service manager stores standard error. Every standard-error entry is bounded by `LogFileLimits.maximumEntryBytes`, written whole under one lock, and a failed write is ignored. Off Apple platforms the log file lives under the application data folder in place of `Library`.

### D3: Placeholder agents fail closed (T4)

`Agents/Linux` and `Agents/Windows` are SwiftPM executables outside the Xcode project. They link the portable packages and exit with a non-zero status and a notice on standard error. They never enter an App Store archive.

### D4: The portable check is part of the gate (T1)

`scripts/portable-check.sh` runs `swift test` for every portable package and builds `Agents/Linux` in `swift:6.4-noble`, with the repository mounted read-only and one build volume per branch. The `linux` and `windows` jobs in `PullRequest.yml` run it once CI is enabled ([ADR 0007](0007-pull-request-ci.md)).

## Alternatives considered

- **A shared C++ core.** One language for every host, including a C# or C++ UI. Rejected (T2: the parsers sit on trust boundaries and would lose memory safety; typed `Codable` decoding would go; two toolchains and test suites).
- **Defer all portability work to after v1.0.0.** No cost now. Rejected (T1: a year of Apple-only changes makes the port a rewrite).
- **Separate packages per platform now.** Clean module lines. Rejected for now: the split of `WardAxisFilter` into a portable decision part and the macOS identity and XPC part waits for the port phase, when its shape is known.

## Consequences

- Every change to a portable package must pass `scripts/portable-check.sh` (needs Docker).
- Windows is verified only by the CI job; `Agents/Windows` links Core, Policy and DNS. Filter, Telemetry and Management on Windows are open items of the port phase ([roadmap phase 7](../../roadmap/07-linux-windows.md)).
- Off Apple platforms the configuration cache and erase marker get no file protection class; the port phase sets owner-only file permissions.
- On Windows, `.applicationSupportDirectory` is the roaming profile; the log file must move to the local folder before Telemetry ships there (XPL-106).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `scripts/portable-check.sh` | Script | Every portable package's tests and the Linux agent build on Linux | D1, D2, D4 |
| `PullRequest.yml` `windows` job | CI | Core, Policy and DNS suites and the `Agents/Windows` build on Windows | D1 |
| `FileLoggingTests` on Linux | Test | The entry bound of `FileLogHandler.boundedEntry`, which `ConsoleSink` reuses | D2 |
| `ConsoleSinkTests` on Linux | Test | A private message reaches standard error redacted; an oversize entry is cut | D2 |
| Running `WardAxisAgentLinux` | Manual | Exits with status 69 and a notice | D3 |
