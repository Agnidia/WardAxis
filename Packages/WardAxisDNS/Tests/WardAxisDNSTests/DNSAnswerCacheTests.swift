//
//  DNSAnswerCacheTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder
private typealias Cache = DNSAnswerCache<String>

private let t0 = ContinuousClock.now
private let resolverA = "resolver-a"
private let maximumEntries = DNSCacheLimits.maximumEntries

// MARK: - Wire fixtures

/// A query's or a response's OPT record. The TTL field holds the extended RCODE, the version
/// and the flags, and the class field holds the sender's UDP payload size.
struct CacheOPT: Sendable {
    var payloadSize: UInt16 = 1232
    var ttl: UInt32 = 0
    var options: [UInt8] = []
    
    var wire: [UInt8] {
        Wire.record([0], type: .opt, recordClass: DNSRecordClass(rawValue: payloadSize), ttl: ttl, rdata: options)
    }
}

private func queryWire(
    id: UInt16 = 0x1234,
    labels: [String] = ["example", "com"],
    type: DNSRecordType = .a,
    flags: UInt16 = 0x0100,
    opt: CacheOPT? = nil
) -> [UInt8] {
    Wire.header(id: id, flags: flags, qd: 1, ar: opt == nil ? 0 : 1)
        + Wire.question(Wire.name(labels), type: type)
        + (opt?.wire ?? [])
}

private func aRecord(ttl: UInt32, owner: [UInt8] = Wire.pointer(12)) -> [UInt8] {
    Wire.record(owner, type: .a, ttl: ttl, rdata: Wire.Sample.ipv4Address)
}

/// An SOA whose opaque RDATA holds compression pointers: the shape a cache must not re-encode.
private func soaRecord(ttl: UInt32) -> [UInt8] {
    Wire.record(Wire.pointer(12), type: .soa, ttl: ttl, rdata: Wire.Sample.soaRData)
}

private func responseWire(
    id: UInt16 = 0x1234,
    labels: [String] = ["example", "com"],
    type: DNSRecordType = .a,
    flags: UInt16 = 0x8180,
    answers: [[UInt8]] = [aRecord(ttl: 60)],
    authorities: [[UInt8]] = [],
    additionals: [[UInt8]] = [],
    opt: CacheOPT? = nil
) -> [UInt8] {
    let header = Wire.header(
        id: id,
        flags: flags,
        qd: 1,
        an: UInt16(answers.count),
        ns: UInt16(authorities.count),
        ar: UInt16(additionals.count + (opt == nil ? 0 : 1))
    )
    return header
        + Wire.question(Wire.name(labels), type: type)
        + Array(answers.joined())
        + Array(authorities.joined())
        + Array(additionals.joined())
        + (opt?.wire ?? [])
}

/// A response of exactly `length` bytes: one TXT answer whose opaque RDATA is the filler.
private func responseWire(length: Int, ttl: UInt32 = 60, opt: CacheOPT? = nil) -> [UInt8] {
    let empty = responseWire(answers: [Wire.record(Wire.pointer(12), type: .txt, ttl: ttl)], opt: opt)
    precondition(length >= empty.count)
    let filler = [UInt8](repeating: 0x41, count: length - empty.count)
    return responseWire(answers: [Wire.record(Wire.pointer(12), type: .txt, ttl: ttl, rdata: filler)], opt: opt)
}

/// A query and the cache key it maps to, through the same admission the proxy uses.
private struct Probe {
    let query: DNSAdmittedQuery
    let key: Cache.Key
    
    init(_ wire: [UInt8], resolver: String = resolverA) throws {
        query = try DNSExchangeCheck.query(wire)
        key = try #require(Cache.key(for: query, resolver: resolver))
    }
}

private func probe(_ index: Int, resolver: String = resolverA) throws -> Probe {
    try Probe(queryWire(labels: ["n\(index)", "test"]), resolver: resolver)
}

private func response(for index: Int, ttl: UInt32 = 3600) -> [UInt8] {
    responseWire(labels: ["n\(index)", "test"], answers: [aRecord(ttl: ttl)])
}

@discardableResult
private func store(_ cache: Cache, _ response: [UInt8], for probe: Probe, at now: ContinuousClock.Instant = t0) throws -> Bool {
    try cache.store(DNSCheckedResponse(wire: response, message: DNSMessage(wire: response)), for: probe.key, now: now)
}

private func serve(_ cache: Cache, _ probe: Probe, at now: ContinuousClock.Instant = t0, transport: DNSTransport = .stream) -> [UInt8]? {
    cache.lookup(probe.key, answering: probe.query, transport: transport, now: now)
}

private func fill(_ cache: Cache, _ count: Int, ttl: UInt32 = 3600, at now: ContinuousClock.Instant = t0) throws {
    for index in 0..<count {
        try store(cache, response(for: index, ttl: ttl), for: probe(index), at: now)
    }
}

// MARK: - Table cases

struct CacheStoreCase: Sendable, CustomTestStringConvertible {
    let name: String
    let query: [UInt8]
    let response: [UInt8]
    
    var testDescription: String {
        name
    }
}

private let plainQuery = queryWire()
private let edns = CacheOPT()

private let refusedStores: [CacheStoreCase] = [
    CacheStoreCase(name: "NXDOMAIN", query: plainQuery, response: responseWire(flags: 0x8183)),
    CacheStoreCase(name: "SERVFAIL", query: plainQuery, response: responseWire(flags: 0x8182)),
    CacheStoreCase(name: "REFUSED", query: plainQuery, response: responseWire(flags: 0x8185)),
    CacheStoreCase(name: "TC set", query: plainQuery, response: responseWire(flags: 0x8380)),
    CacheStoreCase(name: "no answers (NODATA)", query: plainQuery, response: responseWire(answers: [], authorities: [soaRecord(ttl: 900)])),
    CacheStoreCase(name: "a TTL of 0 in an answer", query: plainQuery, response: responseWire(answers: [aRecord(ttl: 300), aRecord(ttl: 0)])),
    CacheStoreCase(name: "a TTL of 0 in the authority section", query: plainQuery, response: responseWire(authorities: [soaRecord(ttl: 0)])),
    CacheStoreCase(name: "a TTL of 0 in the additional section", query: plainQuery, response: responseWire(additionals: [aRecord(ttl: 0)])),
    CacheStoreCase(name: "a TTL of 2^31", query: plainQuery, response: responseWire(answers: [aRecord(ttl: 0x80000000)])),
    CacheStoreCase(name: "a TTL of 2^32 - 1", query: plainQuery, response: responseWire(answers: [aRecord(ttl: 0xFFFFFFFF)])),
    CacheStoreCase(name: "a TTL of 2^31 in the authority section", query: plainQuery, response: responseWire(authorities: [soaRecord(ttl: 0x80000000)])),
    CacheStoreCase(name: "an OPT with an option", query: queryWire(opt: edns), response: responseWire(opt: CacheOPT(options: Wire.Sample.optOptions))),
    CacheStoreCase(name: "an OPT when the query had none", query: plainQuery, response: responseWire(opt: edns)),
    CacheStoreCase(name: "a non-zero extended RCODE", query: queryWire(opt: edns), response: responseWire(opt: CacheOPT(ttl: 0x01000000))),
    CacheStoreCase(name: "RD clear where the query set it", query: plainQuery, response: responseWire(flags: 0x8080)),
    CacheStoreCase(name: "RD set where the query clear it", query: queryWire(flags: 0x0000), response: responseWire(flags: 0x8180)),
    CacheStoreCase(name: "CD set where the query clear it", query: plainQuery, response: responseWire(flags: 0x8190)),
    CacheStoreCase(name: "CD clear where the query set it", query: queryWire(flags: 0x0110), response: responseWire(flags: 0x8180)),
    CacheStoreCase(name: "DO clear where the query set it", query: queryWire(opt: CacheOPT(ttl: 0x8000)), response: responseWire(opt: CacheOPT())),
    CacheStoreCase(name: "DO set where the query clear it", query: queryWire(opt: edns), response: responseWire(opt: CacheOPT(ttl: 0x8000))),
    CacheStoreCase(name: "no OPT where the query set DO", query: queryWire(opt: CacheOPT(ttl: 0x8000)), response: responseWire()),
    CacheStoreCase(name: "no OPT where the query had EDNS", query: queryWire(opt: edns), response: responseWire()),
    CacheStoreCase(name: "another name than the key", query: plainQuery, response: responseWire(labels: ["other", "com"])),
    CacheStoreCase(name: "another type than the key", query: plainQuery, response: responseWire(type: .aaaa)),
    CacheStoreCase(name: "no question", query: plainQuery, response: Wire.header(flags: 0x8180, an: 1) + aRecord(ttl: 60, owner: Wire.name(["example", "com"]))),
    CacheStoreCase(name: "the response flag clear", query: plainQuery, response: responseWire(flags: 0x0100)),
    CacheStoreCase(name: "an opcode other than 0", query: plainQuery, response: responseWire(flags: 0x8980))
]

struct CacheShape: Sendable {
    var resolver = resolverA
    var type: DNSRecordType = .a
    var flags: UInt16 = 0x0100
    var opt: CacheOPT?
    
    var wire: [UInt8] {
        queryWire(type: type, flags: flags, opt: opt)
    }
}

struct CacheKeyCase: Sendable, CustomTestStringConvertible {
    let name: String
    let stored: CacheShape
    let other: CacheShape
    
    var testDescription: String {
        name
    }
}

private let isolatedKeys: [CacheKeyCase] = [
    CacheKeyCase(name: "another resolver", stored: CacheShape(), other: CacheShape(resolver: "resolver-b")),
    CacheKeyCase(name: "another type", stored: CacheShape(), other: CacheShape(type: .aaaa)),
    CacheKeyCase(name: "RD clear", stored: CacheShape(), other: CacheShape(flags: 0x0000)),
    CacheKeyCase(name: "CD set", stored: CacheShape(), other: CacheShape(flags: 0x0110)),
    CacheKeyCase(name: "EDNS where the stored query had none", stored: CacheShape(), other: CacheShape(opt: CacheOPT())),
    CacheKeyCase(name: "no EDNS where the stored query had it", stored: CacheShape(opt: CacheOPT()), other: CacheShape()),
    CacheKeyCase(name: "DO set where the stored query had it clear", stored: CacheShape(opt: CacheOPT()), other: CacheShape(opt: CacheOPT(ttl: 0x8000))),
    CacheKeyCase(name: "DO clear where the stored query had it set", stored: CacheShape(opt: CacheOPT(ttl: 0x8000)), other: CacheShape(opt: CacheOPT()))
]

private func admitted(_ wire: [UInt8]) throws -> DNSAdmittedQuery {
    try DNSExchangeCheck.query(wire)
}

struct CacheBypassCase: Sendable, CustomTestStringConvertible {
    let name: String
    let wire: [UInt8]
    
    var testDescription: String {
        name
    }
}

private let bypassing: [CacheBypassCase] = [
    CacheBypassCase(name: "an EDNS option", wire: queryWire(opt: CacheOPT(options: Wire.Sample.optOptions))),
    CacheBypassCase(name: "ANY", wire: queryWire(type: .any)),
    CacheBypassCase(name: "AXFR", wire: queryWire(type: DNSRecordType(rawValue: 252))),
    CacheBypassCase(name: "IXFR", wire: queryWire(type: DNSRecordType(rawValue: 251))),
    CacheBypassCase(name: "an answer record", wire: Wire.header(qd: 1, an: 1) + Wire.question(Wire.name(["example", "com"]), type: .a) + aRecord(ttl: 60)),
    CacheBypassCase(name: "an authority record", wire: Wire.header(qd: 1, ns: 1) + Wire.question(Wire.name(["example", "com"]), type: .a) + soaRecord(ttl: 60)),
    CacheBypassCase(name: "an additional record that is not OPT", wire: Wire.header(qd: 1, ar: 1) + Wire.question(Wire.name(["example", "com"]), type: .a) + aRecord(ttl: 60))
]

/// TB10: the answers come from the path to a resolver and the queries from any local process.
/// A hit never hands one requester an answer shaped for another, and a flood never grows the cache.
@Suite("DNS answer cache")
struct DNSAnswerCacheTests {
    // MARK: - Expiry (acceptance, ticket #31)
    
    @Test
    func `Given a cached answer with TTL 60, a lookup at 59 seconds hits and at 60 seconds goes upstream`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        #expect(try store(cache, responseWire(answers: [aRecord(ttl: 60)]), for: probe))
        
        #expect(serve(cache, probe, at: t0 + .seconds(59)) != nil)
        #expect(cache.count == 1)
        #expect(serve(cache, probe, at: t0 + .seconds(60)) == nil)
    }
    
    @Test
    func `An entry is live until the last instant before its expiry`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(answers: [aRecord(ttl: 60)]), for: probe)
        
        #expect(serve(cache, probe, at: t0 + .milliseconds(59_999)) != nil)
        #expect(serve(cache, probe, at: t0 + .seconds(60)) == nil)
    }
    
    @Test(arguments: [60, 61, 600, 3600, 86_400])
    func `An entry stays a miss at and after its expiry, and the expired entry is removed`(seconds: Int) throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(answers: [aRecord(ttl: 60)]), for: probe)
        #expect(cache.count == 1)
        
        #expect(serve(cache, probe, at: t0 + .seconds(seconds)) == nil)
        #expect(cache.count == 0)
        #expect(serve(cache, probe, at: t0 + .seconds(seconds)) == nil)
    }
    
    @Test
    func `A hit does not extend the life of its entry`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(answers: [aRecord(ttl: 60)]), for: probe)
        
        for second in stride(from: 10, through: 59, by: 7) {
            #expect(serve(cache, probe, at: t0 + .seconds(second)) != nil)
        }
        #expect(serve(cache, probe, at: t0 + .seconds(60)) == nil)
    }
    
    @Test
    func `The entry lives as long as its shortest record`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(answers: [aRecord(ttl: 3000), aRecord(ttl: 45)], additionals: [aRecord(ttl: 900)]), for: probe)
        
        #expect(serve(cache, probe, at: t0 + .seconds(44)) != nil)
        #expect(serve(cache, probe, at: t0 + .seconds(45)) == nil)
    }
    
    @Test
    func `Storing again replaces the entry and restarts its life`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(answers: [aRecord(ttl: 60)]), for: probe)
        try store(cache, responseWire(answers: [aRecord(ttl: 60)]), for: probe, at: t0 + .seconds(30))
        
        #expect(cache.count == 1)
        #expect(serve(cache, probe, at: t0 + .seconds(89)) != nil)
        #expect(serve(cache, probe, at: t0 + .seconds(90)) == nil)
    }
    
    // MARK: - Serving (D4)
    
    @Test(arguments: [(0, 0), (999, 0), (1000, 1), (30_900, 30), (119_999, 119)])
    func `Every served TTL falls by the elapsed whole seconds and the OPT field stays`(milliseconds: Int, elapsed: UInt32) throws {
        let optTTL: UInt32 = 0x00008000
        let cache = Cache()
        let probe = try Probe(queryWire(opt: CacheOPT(ttl: optTTL)))
        let glue = aRecord(ttl: 200, owner: Wire.name(["glue", "example", "com"]))
        let stored = responseWire(
            answers: [aRecord(ttl: 300), aRecord(ttl: 120)],
            authorities: [soaRecord(ttl: 600)],
            additionals: [glue],
            opt: CacheOPT(ttl: optTTL)
        )
        try store(cache, stored, for: probe)
        
        let served = try DNSMessage(wire: #require(serve(cache, probe, at: t0 + .milliseconds(milliseconds))))
        
        #expect(served.answers.map(\.ttl) == [300 - elapsed, 120 - elapsed])
        #expect(served.authorities.map(\.ttl) == [600 - elapsed])
        #expect(served.additionals.filter { $0.type != .opt }.map(\.ttl) == [200 - elapsed])
        #expect(served.opt?.ttl == optTTL)
    }
    
    @Test
    func `Serving rewrites the TTL fields and nothing else, so opaque RDATA is not re-encoded`() throws {
        let optTTL: UInt32 = 0x00008000
        let cache = Cache()
        let probe = try Probe(queryWire(opt: CacheOPT(ttl: optTTL)))
        let stored = responseWire(
            answers: [aRecord(ttl: 300)],
            authorities: [soaRecord(ttl: 600)],
            additionals: [aRecord(ttl: 200)],
            opt: CacheOPT(ttl: optTTL)
        )
        try store(cache, stored, for: probe)
        
        let unchanged = try #require(serve(cache, probe, at: t0))
        let aged = try #require(serve(cache, probe, at: t0 + .seconds(40)))
        
        #expect(unchanged == stored)
        #expect(aged.count == stored.count)
        let allowed = try Set(DNSMessage(wire: stored).ttlOffsets.flatMap { $0..<$0 + 4 })
        let changed = stored.indices.filter { stored[$0] != aged[$0] }
        #expect(!changed.isEmpty)
        #expect(changed.allSatisfy(allowed.contains))
    }
    
    @Test
    func `A TTL above 3600 is served as 3600 less the elapsed time and the entry expires at 3600`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(answers: [aRecord(ttl: 86_400)]), for: probe)
        
        let early = try DNSMessage(wire: #require(serve(cache, probe, at: t0 + .seconds(10))))
        let late = try DNSMessage(wire: #require(serve(cache, probe, at: t0 + .seconds(3599))))
        
        #expect(early.answers.map(\.ttl) == [3590])
        #expect(late.answers.map(\.ttl) == [1])
        #expect(serve(cache, probe, at: t0 + .seconds(3600)) == nil)
    }
    
    @Test
    func `A record above the cap falls from the cap, not from its own TTL, next to a shorter one`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(answers: [aRecord(ttl: 7200), aRecord(ttl: 100)]), for: probe)
        
        let served = try DNSMessage(wire: #require(serve(cache, probe, at: t0 + .seconds(10))))
        
        #expect(served.answers.map(\.ttl) == [3590, 90])
    }
    
    @Test
    func `The largest TTL a resolver may send is stored and capped, not refused`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        
        #expect(try store(cache, responseWire(answers: [aRecord(ttl: 0x7FFFFFFF)]), for: probe))
        
        let served = try DNSMessage(wire: #require(serve(cache, probe)))
        #expect(served.answers.map(\.ttl) == [DNSProxyLimits.maximumTTL])
    }
    
    @Test
    func `A lookup that reads a clock before the store serves the stored TTL, never a larger one`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(answers: [aRecord(ttl: 60)]), for: probe, at: t0 + .seconds(10))
        
        let served = try DNSMessage(wire: #require(serve(cache, probe, at: t0)))
        
        #expect(served.answers.map(\.ttl) == [60])
    }
    
    @Test
    func `The served ID is the new query's and the answer passes the exchange check`() throws {
        let cache = Cache()
        let first = try Probe(queryWire(id: 0x1111))
        let second = try Probe(queryWire(id: 0xBEEF))
        try store(cache, responseWire(id: 0x1111), for: first)
        #expect(first.key == second.key)
        
        let served = try #require(serve(cache, second, at: t0 + .seconds(5)))
        
        let message = try DNSExchangeCheck.response(served, to: second.query.identity).message
        #expect(message.header.id == 0xBEEF)
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try DNSExchangeCheck.response(served, to: first.query.identity)
        }
    }
    
    @Test
    func `A DNS 0x20 query gets the case of its own name echoed`() throws {
        let cache = Cache()
        let lower = try Probe(queryWire())
        let randomized = try Probe(queryWire(labels: ["eXaMpLe", "CoM"]))
        try store(cache, responseWire(), for: lower)
        #expect(lower.key == randomized.key)
        
        let served = try #require(serve(cache, randomized, at: t0 + .seconds(1)))
        
        let message = try DNSExchangeCheck.response(served, to: randomized.query.identity).message
        #expect(message.question?.name == Wire.dnsName("eXaMpLe", "CoM"))
        #expect(message.answers.first?.name == Wire.dnsName("eXaMpLe", "CoM"))
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(served, to: lower.query.identity)
        }
    }
    
    @Test
    func `An answer stored with a randomized case is served to a lowercase query in lowercase`() throws {
        let cache = Cache()
        let randomized = try Probe(queryWire(labels: ["eXaMpLe", "CoM"]))
        let lower = try Probe(queryWire())
        
        #expect(try store(cache, responseWire(labels: ["eXaMpLe", "CoM"]), for: randomized))
        
        let served = try #require(serve(cache, lower))
        try DNSExchangeCheck.response(served, to: lower.query.identity)
    }
    
    // MARK: - Bounds (D3, C3)
    
    @Test
    func `The 1,025th entry evicts the least recently used one, and a lookup counts as a use`() throws {
        let cache = Cache()
        try fill(cache, maximumEntries)
        #expect(cache.count == maximumEntries)
        #expect(try serve(cache, probe(0), at: t0 + .seconds(1)) != nil)
        
        try store(cache, response(for: maximumEntries), for: probe(maximumEntries), at: t0 + .seconds(2))
        
        #expect(cache.count == maximumEntries)
        #expect(try serve(cache, probe(1), at: t0 + .seconds(3)) == nil)
        #expect(try serve(cache, probe(0), at: t0 + .seconds(3)) != nil)
        #expect(try serve(cache, probe(2), at: t0 + .seconds(3)) != nil)
        #expect(try serve(cache, probe(maximumEntries), at: t0 + .seconds(3)) != nil)
    }
    
    @Test
    func `Expired entries are evicted before a live one, even when the expired one was used last`() throws {
        let cache = Cache()
        let expiring = 5
        try fill(cache, maximumEntries - expiring)
        for index in maximumEntries - expiring..<maximumEntries {
            try store(cache, response(for: index, ttl: 10), for: probe(index))
            #expect(try serve(cache, probe(index), at: t0 + .seconds(1)) != nil)
        }
        #expect(cache.count == maximumEntries)
        
        try store(cache, response(for: maximumEntries), for: probe(maximumEntries), at: t0 + .seconds(11))
        
        #expect(cache.count == maximumEntries)
        #expect(try serve(cache, probe(0), at: t0 + .seconds(11)) != nil)
        #expect(try serve(cache, probe(maximumEntries), at: t0 + .seconds(11)) != nil)
        // One expired entry made room, so every live one is still held.
        let live = try (0..<maximumEntries - expiring).filter { try serve(cache, probe($0), at: t0 + .seconds(11)) != nil }
        #expect(live.count == maximumEntries - expiring)
    }
    
    @Test
    func `Storing a key that is already held at the limit evicts nothing`() throws {
        let cache = Cache()
        try fill(cache, maximumEntries)
        
        #expect(try store(cache, response(for: 7), for: probe(7), at: t0 + .seconds(1)))
        
        #expect(cache.count == maximumEntries)
        #expect(try serve(cache, probe(0), at: t0 + .seconds(2)) != nil)
        #expect(try serve(cache, probe(maximumEntries - 1), at: t0 + .seconds(2)) != nil)
    }
    
    @Test
    func `A flood of 10,000 unique names keeps the cache at or below 1,024 entries`() throws {
        let cache = Cache()
        var peak = 0
        
        for index in 0..<10_000 {
            try store(cache, response(for: index), for: probe(index), at: t0 + .milliseconds(index))
            peak = max(peak, cache.count)
        }
        
        #expect(peak <= maximumEntries)
        #expect(cache.count == maximumEntries)
    }
    
    @Test
    func `An answer of 4,096 bytes is stored and one of 4,097 is not`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        
        #expect(try store(cache, responseWire(length: DNSCacheLimits.maximumEntryLength + 1), for: probe) == false)
        #expect(cache.count == 0)
        #expect(try store(cache, responseWire(length: DNSCacheLimits.maximumEntryLength), for: probe))
        #expect(cache.count == 1)
    }
    
    // MARK: - Store refusals (D3)
    
    @Test(arguments: refusedStores)
    func `A response that breaks a store rule is not stored and never answers`(refused: CacheStoreCase) throws {
        let cache = Cache()
        let probe = try Probe(refused.query)
        
        #expect(try store(cache, refused.response, for: probe) == false)
        
        #expect(cache.count == 0)
        #expect(serve(cache, probe) == nil)
    }
    
    @Test
    func `A response that repeats the RD and CD flags of its query is stored`() throws {
        let cache = Cache()
        let probe = try Probe(queryWire(flags: 0x0110))
        
        #expect(try store(cache, responseWire(flags: 0x8190), for: probe))
        #expect(serve(cache, probe) != nil)
    }
    
    @Test
    func `Two pipelined queries with one ID and name but another CD cannot fill each other's key`() throws {
        let cache = Cache()
        let checking = try Probe(queryWire(flags: 0x0100))
        let validating = try Probe(queryWire(flags: 0x0110))
        #expect(checking.key != validating.key)
        
        // The resolver's answer to the second query is matched to the first.
        #expect(try store(cache, responseWire(flags: 0x8190), for: checking) == false)
        #expect(try store(cache, responseWire(flags: 0x8190), for: validating))
        
        #expect(serve(cache, checking) == nil)
        #expect(serve(cache, validating) != nil)
    }
    
    @Test
    func `A response whose question differs from the key only by case is stored`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        
        #expect(try store(cache, responseWire(labels: ["EXAMPLE", "Com"]), for: probe))
    }
    
    @Test
    func `A response OPT without options is stored when the query had an OPT`() throws {
        let cache = Cache()
        let probe = try Probe(queryWire(opt: CacheOPT(ttl: 0x8000)))
        
        #expect(try store(cache, responseWire(opt: CacheOPT(ttl: 0x8000)), for: probe))
        
        let served = try DNSMessage(wire: #require(serve(cache, probe)))
        #expect(served.opt?.ttl == 0x8000)
    }
    
    // MARK: - Key isolation (D2, C2, C7)
    
    @Test(arguments: isolatedKeys)
    func `A query that differs in the key never gets the stored answer`(isolated: CacheKeyCase) throws {
        let cache = Cache()
        let stored = try Probe(isolated.stored.wire, resolver: isolated.stored.resolver)
        let other = try Probe(isolated.other.wire, resolver: isolated.other.resolver)
        let opt = isolated.stored.opt.map { CacheOPT(ttl: $0.ttl) }
        try store(cache, responseWire(type: isolated.stored.type, opt: opt), for: stored)
        
        #expect(other.key != stored.key)
        #expect(serve(cache, other) == nil)
        #expect(serve(cache, stored) != nil)
    }
    
    @Test
    func `The AD bit of a query is not part of the key, and the answer keeps the resolver's own AD`() throws {
        let cache = Cache()
        let plain = try Probe(queryWire(flags: 0x0100))
        let asking = try Probe(queryWire(flags: 0x0120))
        #expect(plain.key == asking.key)
        
        #expect(try store(cache, responseWire(flags: 0x81A0), for: asking))
        
        let served = try DNSMessage(wire: #require(serve(cache, plain)))
        #expect(served.header.isAuthenticData)
    }
    
    @Test
    func `Two pipelined queries with one ID and name, one with EDNS and one without, cannot fill each other's key`() throws {
        let cache = Cache()
        let plain = try Probe(queryWire())
        let extended = try Probe(queryWire(opt: edns))
        #expect(plain.key != extended.key)
        
        // Each response is matched to the other's query.
        #expect(try store(cache, responseWire(opt: edns), for: plain) == false)
        #expect(try store(cache, responseWire(), for: extended) == false)
        #expect(try store(cache, responseWire(opt: edns), for: extended))
        #expect(try store(cache, responseWire(), for: plain))
    }
    
    // MARK: - Close and reopen (ADR 0035 D3)
    
    @Test
    func `A store after removeAll is refused, so a late exchange cannot fill a stopped cache`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(), for: probe)
        
        cache.removeAll()
        
        #expect(try store(cache, responseWire(), for: probe) == false)
        #expect(cache.count == 0)
        #expect(serve(cache, probe) == nil)
    }
    
    @Test
    func `Reopening lets the cache store again, and it starts empty`() throws {
        let cache = Cache()
        let probe = try Probe(plainQuery)
        try store(cache, responseWire(), for: probe)
        cache.removeAll()
        
        cache.reopen()
        
        #expect(cache.count == 0)
        #expect(try store(cache, responseWire(), for: probe))
        #expect(serve(cache, probe) != nil)
    }
    
    @Test
    func `A different ID, case, or advertised UDP size shares the entry`() throws {
        let stored = try Probe(queryWire(opt: CacheOPT(payloadSize: 1232)))
        
        #expect(try Probe(queryWire(id: 0x0001, opt: CacheOPT(payloadSize: 1232))).key == stored.key)
        #expect(try Probe(queryWire(labels: ["EXAMPLE", "COM"], opt: CacheOPT(payloadSize: 1232))).key == stored.key)
        #expect(try Probe(queryWire(opt: CacheOPT(payloadSize: 4096))).key == stored.key)
    }
    
    @Test(arguments: bypassing)
    func `A query that must bypass the cache has no key`(bypass: CacheBypassCase) throws {
        let query = try admitted(bypass.wire)
        
        #expect(Cache.key(for: query, resolver: resolverA) == nil)
    }
    
    @Test
    func `A query with an empty OPT or none has a key`() throws {
        #expect(try Cache.key(for: admitted(plainQuery), resolver: resolverA) != nil)
        #expect(try Cache.key(for: admitted(queryWire(opt: CacheOPT(ttl: 0x8000))), resolver: resolverA) != nil)
    }
    
    // MARK: - UDP size (D4, C9)
    
    @Test(arguments: [
        (nil as UInt16?, 512),
        (1232 as UInt16?, 1232),
        (4096 as UInt16?, 4096),
        (512 as UInt16?, 512),
        (100 as UInt16?, 512),
        (0 as UInt16?, 512)
    ])
    func `The UDP limit is 512 bytes, or the larger OPT payload size`(payloadSize: UInt16?, expected: Int) throws {
        let query = try admitted(queryWire(opt: payloadSize.map { CacheOPT(payloadSize: $0) }))
        
        #expect(Cache.udpLimit(for: query) == expected)
    }
    
    @Test(arguments: [
        (nil as UInt16?, 512, true),
        (nil as UInt16?, 513, false),
        (1232 as UInt16?, 1232, true),
        (1232 as UInt16?, 1233, false),
        (100 as UInt16?, 512, true),
        (100 as UInt16?, 513, false)
    ])
    func `Over UDP an entry longer than the limit is a miss`(payloadSize: UInt16?, length: Int, hits: Bool) throws {
        let cache = Cache()
        let probe = try Probe(queryWire(opt: payloadSize.map { CacheOPT(payloadSize: $0) }))
        try store(cache, responseWire(length: length, opt: payloadSize.map { _ in CacheOPT() }), for: probe)
        
        #expect((serve(cache, probe, transport: .datagram) != nil) == hits)
        #expect(serve(cache, probe, transport: .stream) != nil)
        #expect(cache.count == 1)
    }
    
    // MARK: - Poisoning (C1)
    
    @Test
    func `An additional record for another name never answers a query for that name`() throws {
        let cache = Cache()
        let evil = try Probe(queryWire(labels: ["evil", "example"]))
        let bank = try Probe(queryWire(labels: ["bank", "example"]))
        let poisoned = responseWire(
            labels: ["evil", "example"],
            answers: [aRecord(ttl: 300)],
            additionals: [aRecord(ttl: 300, owner: Wire.name(["bank", "example"]))]
        )
        
        #expect(try store(cache, poisoned, for: evil))
        
        #expect(serve(cache, bank) == nil)
        #expect(cache.count == 1)
    }
    
    @Test
    func `An answer record for another name never answers a query for that name`() throws {
        let cache = Cache()
        let evil = try Probe(queryWire(labels: ["evil", "example"]))
        let bank = try Probe(queryWire(labels: ["bank", "example"]))
        let poisoned = responseWire(
            labels: ["evil", "example"],
            answers: [aRecord(ttl: 300), aRecord(ttl: 300, owner: Wire.name(["bank", "example"]))]
        )
        
        try store(cache, poisoned, for: evil)
        
        #expect(serve(cache, bank) == nil)
    }
    
    @Test
    func `A response that answers another question than its key is refused, so a key cannot be filled with it`() throws {
        let cache = Cache()
        let bank = try Probe(queryWire(labels: ["bank", "example"]))
        
        #expect(try store(cache, responseWire(labels: ["evil", "example"]), for: bank) == false)
        
        #expect(serve(cache, bank) == nil)
    }
    
    // MARK: - Lifetime
    
    @Test
    func `removeAll empties the cache and every lookup goes upstream`() throws {
        let cache = Cache()
        try fill(cache, 3)
        #expect(cache.count == 3)
        
        cache.removeAll()
        
        #expect(cache.count == 0)
        for index in 0..<3 {
            #expect(try serve(cache, probe(index)) == nil)
        }
    }
    
    // MARK: - Concurrency
    
    @Test
    func `Concurrent stores and lookups stay within the bound and serve intact answers`() async {
        let cache = Cache()
        let defects = await withTaskGroup(of: Int.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    var defects = 0
                    for round in 0..<500 {
                        // Even rounds use names every worker shares, so keys collide; odd rounds add fresh ones.
                        let index = round.isMultiple(of: 2) ? round : worker * 1000 + round
                        if !exercise(cache, index: index, round: round) || cache.count > maximumEntries {
                            defects += 1
                        }
                    }
                    return defects
                }
            }
            return await group.reduce(0, +)
        }
        
        #expect(defects == 0)
        #expect(cache.count <= maximumEntries)
    }
}

/// One store and one lookup for a name. Non-throwing, so a task group can run it; `false` is a defect.
private func exercise(_ cache: Cache, index: Int, round: Int) -> Bool {
    let labels = ["c\(index)", "test"]
    let wire = responseWire(labels: labels, answers: [aRecord(ttl: round.isMultiple(of: 3) ? 5 : 3600)])
    guard let query = try? DNSExchangeCheck.query(queryWire(id: UInt16(truncatingIfNeeded: round), labels: labels)),
          let key = Cache.key(for: query, resolver: resolverA),
          let message = try? DNSMessage(wire: wire)
    else {
        return false
    }
    cache.store(DNSCheckedResponse(wire: wire, message: message), for: key, now: t0 + .seconds(round % 20))
    guard let served = cache.lookup(key, answering: query, transport: .stream, now: t0 + .seconds(10)) else {
        // Another worker's flood may have evicted it already, and a short TTL has expired by now.
        return true
    }
    return (try? DNSExchangeCheck.response(served, to: query.identity)) != nil
}
