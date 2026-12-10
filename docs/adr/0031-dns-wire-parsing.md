# ADR 0031: Bounded DNS wire-format parsing

## Status

Accepted on 2026-12-05 (NET-017, #28).

Amended on 2026-12-06 (#30): the DNS converter admits `_` in a label, and NET-018 decides only a query with opcode 0 and class IN. See [ADR 0033](0033-dns-domain-policy.md) D1, D2, D5.

Amended on 2026-12-10 (NET-025, #37): the packet tunnel links `WardAxisDNS`. `DNSTunnelDatagram` parses the IP and UDP headers before `DNSMessage(wire:)` and passes the payload from index 0. See [ADR 0040](0040-packet-tunnel-dns-filter.md) D2.

## Context

The macOS DNS proxy (NET-016) and the tvOS packet tunnel (NET-025) both read DNS messages in wire form ([roadmap 1.4](../../roadmap/01-network-security.md#14-optional-dns-security)). Domain policy (NET-018) and the TTL cache (NET-019) need the query name, the answers and their TTLs. Both providers run on every DNS query of the device, so one parser serves both. It lives in the new `WardAxisDNS` package. `WardAxisFilter` is the macOS content filter and does not suit a tvOS consumer.

| Constraint | Source |
|---|---|
| Bounded parser, fuzz-ready entry point, malformed-input tests | #28 |
| A malformed packet returns a typed error without a crash | #28 |
| Bound untrusted input before allocation; fail closed | [ADR 0012](0012-bounded-client-processing.md) D2, [AGENTS.md](../../AGENTS.md) |
| Never log matched content | [AGENTS.md](../../AGENTS.md), [LOGGING.md](../LOGGING.md) |
| Shared by macOS and tvOS providers | [roadmap 1.4](../../roadmap/01-network-security.md#14-optional-dns-security) |
| The name stays raw; host normalization is ADR 0017 | [ADR 0017](0017-host-name-matching.md) D1 |

Trust boundary: TB10 ([THREAT-MODEL.md](../THREAT-MODEL.md#trust-boundaries)). A query comes from any local process (X2). A response comes from the upstream resolver or from anything on the path to it (X1).

| Threat | Example |
|---|---|
| W1: Input exhausts memory or CPU | A 12-byte header that declares 65,535 answers, so the parser reserves space for them; a 14.6 KB message whose 1,023 records point at one 127-label name, so each label is copied 2,047 times |
| W2: A compression pointer never ends | A pointer to itself, or two pointers to each other |
| W3: A read leaves the buffer or an integer traps | RDLENGTH past the end of the message; a pointer past the end; an offset sum that overflows |
| W4: Two readers see different content | Bytes after the declared sections; a CNAME whose name ends before or after its RDLENGTH; an A record with 5 bytes |
| W5: An ambiguous query escapes the policy | QDCOUNT 2, where the policy checks the first name and the resolver answers the second |
| W6: The error leaks the query | An error string that holds the name, so a log line records the user's browsing |

## Decision

### D1: Budgets before allocation (W1)

| Limit | Value | Error |
|---|---|---|
| Message length | 1 to 65,535 bytes, checked before the copy and before any parse | `empty`, `oversizeMessage` |
| Questions | 0 or 1, exposed as an optional `question` | `tooManyQuestions` |
| Resource records, all three sections together | At most 1,024 | `tooManyRecords` |
| Declared counts against the bytes left | 5 bytes per question, 11 per record at least | `countExceedsLength` |
| Label | At most 63 bytes; the `00` length bits cannot express more | None needed |
| Name | At most 255 wire bytes, counted while it is decoded; at most 127 compression pointers | `nameTooLong` |

The parser reserves array capacity only after the count check.

Compression lets a short message name the same long name many times. Each decoded name is stored flat, as one buffer of length-prefixed labels, never as one allocation per label. One message decodes at most 2,049 names (one question, and an owner and an RDATA name for each of 1,024 records) of at most 255 bytes each, so its names hold at most about 0.5 MB. A 14.6 KB message of 127-label names referenced by 1,023 CNAME records kept 15.1 MB alive and took 10.3 ms to parse with per-label storage; with flat names it keeps 0.70 MB and takes 2.6 ms (`swiftc -O`, one parse).

### D2: Compression pointers point backward only (W2, W3)

A pointer must point below its own offset. After a jump, that offset becomes the upper limit for every later byte of the name, so a label run cannot read back into the pointer that led to it. Pointer offsets strictly decrease, and decoding ends without a counter. A pointer at or after its own offset, or a read that reaches the limit, is `forwardPointer`. A chain of bare pointers adds no bytes to the name, so a separate cap of 127 pointers per name (the most labels a name can hold) bounds that work; past it the name is `nameTooLong`. A pointer into the 12-byte header is `invalidPointer`. Label types `01` (extended labels, deprecated by RFC 6891) and `10` (reserved) are `reservedLabelType`.

### D3: Strict lengths and no trailing data (W3, W4)

- Every read is bounds-checked and throws `truncated`. The reader uses no unsafe pointer and no trapping arithmetic.
- A is exactly 4 bytes and AAAA exactly 16, in every class, and the types hold them as `UInt32` and `UInt128`. A record of another class with a wrong length fails closed. A CNAME, NS or PTR name must end exactly at the end of its RDATA. Any other mismatch is `invalidRDataLength`.
- Other types keep their RDATA opaque, as received. RFC 1035 types with an embedded name, such as SOA and MX, may carry compression pointers relative to the original message. Opaque RDATA is therefore not self-contained, and a caller must not copy it into another message.
- OPT (type 41) appears only in the additional section with the root owner. The owner is checked after decoding, so a pointer to a root name counts as root: every reader sees the same name. As a question type or in another section it is `misplacedOPT`. A second one is `duplicateOPT`.
- A byte after the last declared record is `trailingBytes`.

### D4: At most one question (W5)

A message with more than one question is refused (RFC 9619). The caller applies its fail-closed action to the error. The parser does not choose between names. A message with no question is valid (a FORMERR response can carry none), so the API exposes `question` as an optional: no caller can index into an empty list.

### D5: A closed error with no content (W6)

`DNSParseError` is a closed enum without associated values. `DNSName` equality is byte-exact and the type is not `Hashable`: DNS names compare without case (RFC 4343), so a cache or a chain walk keys on the canonical `FlowHost`, not on raw bytes. A caller can log the case with `privacy: .public`. The error never holds a name, an address or a byte of the message. The parser decides nothing: the opcode, the response code and the TC flag are exposed, and the callers apply the policy.

### D6: One total entry point for fuzzing (W1–W4)

`DNSFuzzEntry.parse(_:)` takes any byte buffer and returns `Result<DNSMessage, DNSParseError>`. It never traps. It refuses an oversize buffer before it copies it. A libFuzzer harness can call it from `LLVMFuzzerTestOneInput`; none is in the tree, because SwiftPM would build it into every `swift test`. The package test suite runs a seeded mutation pass through the same entry point on every `swift test`.

## Alternatives considered

- **Parse with `dnssd` or `res_9_ns_initparse`.** System code, but the C API works on raw pointers, and its bounds and its handling of hostile input are not documented. Rejected (W3).
- **A hop counter alone.** Common in resolvers, but a loop still runs up to the limit, and a forward pointer still reads ahead of the cursor. Rejected (W2). Decreasing pointers end by construction; the cap only bounds work. Real servers emit only backward pointers.
- **Accept trailing bytes.** Tolerant of padding, but the proxy and the upstream could read different content. Rejected (W4).
- **Accept several questions and check each one.** No resolver answers more than one; the extra names would only hide intent. Rejected (W5).
- **Normalize the name in the parser.** One step fewer for NET-018, but ADR 0017 already owns the canonical form. Rejected; the parser keeps raw labels.
- **One array per label.** Natural to read, but a compressed message multiplies allocations by the label count. Rejected (W1); names are stored flat and `labels` is a computed view.
- **A per-message budget on decoded name bytes.** Bounds the same attack, but adds an error that legitimate traffic could reach. Rejected; the flat form makes the bound structural.
- **`Data` or `Span` input.** Avoids one copy, but a `Data` slice keeps its parent's indices, which would misread compression offsets, and the result must own its bytes for the cache. `[UInt8]` keeps indices at zero and the module free of Foundation. A `Span` initializer can be added later without a break.

## Consequences

- NET-016 and NET-025 link `WardAxisDNS` and map each error to their fail-closed action. TCP framing (the two-byte length prefix) stays with the provider.
- NET-018 maps `DNSName.labels` to `FlowHost` (ADR 0017) with a converter next to `FlowHost` in `WardAxisPolicy`. `FlowHost(normalizing:)` alone is not enough: joining labels hides a dot inside a label, and raw non-ASCII bytes would take the IDNA path to a name the resolver never queries (ADR 0017 H6). The converter reads as unknown any label with `0x2E` or a byte outside letters, digits, hyphen and underscore, and the root name, before the join. Labels with `_` (SRV, DKIM, DDR) are hosts for matching; policy patterns never contain `_` ([ADR 0033](0033-dns-domain-policy.md) D2). It also fails closed unless the opcode is 0, a question is present and its class is IN.
- NET-019 reads raw TTLs. RFC 2181 §8 treats a TTL above 2³¹−1 as 0; the cache applies that rule.
- A legitimate response with more than 1,024 records is refused. No common record set comes close.
- The libFuzzer run is a manual step until CI runs (ADR 0007).

## Validation

| Check | Kind | Scope | Decision |
|---|---|---|---|
| `DNSMessageParsingTests` | Package tests | Queries and responses: A, AAAA, CNAME chain, compression, NXDOMAIN, TC, EDNS OPT, no question; an OPT owner given as a pointer to the root; limits at their edge; the compression amplification message parses with flat names | D1, D3–D5 |
| `DNSMalformedInputTests` | Package tests | One case per error: empty, oversize, header only, QDCOUNT 2, counts past the bytes, name 256, 128 chained pointers, reserved label types, self, forward and cyclic pointers, pointer into the header, wrong RDLENGTH (also in classes other than IN), two OPT, OPT in answers or as a question type, trailing bytes | D1–D4 |
| `DNSParserFuzzTests` | Package tests | Seeded mutation of valid messages and random buffers through `DNSFuzzEntry`; no trap, every failure is a `DNSParseError` | D1–D3, D6 |
| libFuzzer: a harness file with `@_cdecl("LLVMFuzzerTestOneInput")` that calls `DNSFuzzEntry.parse(UnsafeRawBufferPointer(start:count:))` and returns 0, built with `swiftc -sanitize=fuzzer,address -parse-as-library` on a swift.org toolchain together with `Packages/WardAxisDNS/Sources/WardAxisDNS/*.swift`, run with `-max_len=65535` | Manual | Coverage-guided fuzzing beyond the seeded pass | D6 |
