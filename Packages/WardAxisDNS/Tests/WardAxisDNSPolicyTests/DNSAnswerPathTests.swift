//
//  DNSAnswerPathTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicy
import WardAxisPolicyTestSupport
@testable import WardAxisDNS
@testable import WardAxisDNSPolicy

private typealias Path = DNSAnswerPath<String>

private let t0 = ContinuousClock.now
private let resolver = "resolver-a"
private let question = ["app", "example"]
private let blockedTarget = ["blocked", "wardaxis", "test"]

private func admitted(_ labels: [String] = question, type: UInt16 = 1) throws -> DNSAdmittedQuery {
    try DNSExchangeCheck.query(queryWire(labels.map { Array($0.utf8) }, type: type))
}

/// The answer a resolver sends for `asked`: a CNAME chain and `addresses` A records, TTL 60.
private func checked(_ asked: DNSAdmittedQuery, cnames: [[String]] = [], addresses: Int = 1) throws -> DNSCheckedResponse {
    let labels = asked.identity.question.name.labels.map { String(decoding: $0, as: UTF8.self) }
    return try DNSExchangeCheck.response(answerWire(labels, cnames: cnames, addresses: addresses), to: asked.identity)
}

private let ipv6Address: [UInt8] = [0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x01]
private let ipv6Value: UInt128 = 0x20010DB8000000000000000000000001

private func wireName(_ labels: [String]) -> [UInt8] {
    labels.flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0]
}

/// An AAAA query with its own ID and case, as a second app or a 0x20 resolver sends it.
private func aaaaQuery(id: UInt16, labels: [String] = question) throws -> DNSAdmittedQuery {
    var wire: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]
    wire += wireName(labels) + [0, 28, 0, 1]
    return try DNSExchangeCheck.query(wire)
}

/// What a resolver sends for `asked`: one AAAA record, TTL 60, owned by the question through a pointer.
private func aaaaResponse(_ asked: DNSAdmittedQuery, address: [UInt8] = ipv6Address) throws -> DNSCheckedResponse {
    let labels = asked.identity.question.name.labels.map { String(decoding: $0, as: UTF8.self) }
    var wire: [UInt8] = [UInt8(asked.identity.id >> 8), UInt8(asked.identity.id & 0xFF), 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0]
    wire += wireName(labels) + [0, 28, 0, 1]
    wire += [0xC0, 0x0C, 0, 28, 0, 1, 0, 0, 0, 60, 0, UInt8(address.count)] + address
    return try DNSExchangeCheck.response(wire, to: asked.identity)
}

private func question(of wire: [UInt8]) throws -> String {
    try #require(DNSMessage(wire: wire).question).name.labels.map { String(decoding: $0, as: UTF8.self) }.joined(separator: ".")
}

/// One decision for a policy that denies `hosts` and allows the rest.
private func decision(denying hosts: String..., application: FlowApplication = .unknown) throws -> DNSQueryDecision {
    try DNSQueryDecision(decider: decider(policy(hosts.map { denyHost($0, identifier: "deny-\($0)") })), application: application)
}

private extension DNSAnswerPath.Preparation {
    var reply: DNSAnswerReply? {
        if case .reply(let reply) = self {
            reply
        } else {
            nil
        }
    }
    
    var forwardKey: DNSCacheKey<Resolver>?? {
        if case .forward(let key, _) = self {
            .some(key)
        } else {
            nil
        }
    }
}

private func document(_ policy: SecurityPolicy) throws -> ProviderPolicyDocument {
    try ProviderPolicyDocument.saved(encoding: policy)
}

private let refusedDocument = ProviderPolicyDocument.saved("not data")

/// A running lifecycle that allows everything, with one query asked on it.
private func running(_ rules: [PolicyRule] = [], mode: PolicyMode = .enforce, revision: Int64 = 2) throws -> DNSPolicyLifecycle {
    let lifecycle = DNSPolicyLifecycle()
    try lifecycle.start(document(policy(rules, mode: mode, revision: revision)))
    return lifecycle
}

private func rcode(_ wire: [UInt8]) throws -> UInt8 {
    try DNSMessage(wire: wire).header.responseCode
}

/// TB10 and ADR 0035 D1: the order of the question, the cache, the self-check, the store and the alias check.
@Suite("DNS answer path")
struct DNSAnswerPathTests {
    // MARK: - Question first
    
    @Test
    func `A denied question is answered with NXDOMAIN and the cache is never read`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        _ = try path.complete(checked(query), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        #expect(path.cache.count == 1)
        
        // Past the expiry: a lookup would remove the entry, so a surviving entry shows the cache was not read.
        let denied = try decision(denying: "app.example")
        let preparation = path.prepare(query, resolver: resolver, transport: .stream, decision: denied, now: t0 + .seconds(120))
        
        let reply = try #require(preparation.reply)
        #expect(reply.outcome == .blocked)
        #expect(try rcode(reply.wire) == 3)
        #expect(path.cache.count == 1)
    }
    
    // MARK: - Failover answers (ADR 0037 D4)
    
    @Test
    func `An answer from a failover resolver is served but never stored under the first resolver's key`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .datagram, decision: open, now: t0).forwardKey ?? nil)
        
        let reply = try path.complete(checked(query), key: key, answeredBy: "resolver-b", query: query, decision: open, now: t0)
        
        #expect(reply.outcome == .answered)
        #expect(path.cache.count == 0)
        // The first resolver's next query still goes upstream: nothing of resolver b stands in for it.
        #expect(path.prepare(query, resolver: resolver, transport: .datagram, decision: open, now: t0).reply == nil)
    }
    
    @Test
    func `An answer from the keyed resolver is stored`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .datagram, decision: open, now: t0).forwardKey ?? nil)
        
        let reply = try path.complete(checked(query), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        
        #expect(reply.outcome == [.stored, .answered])
        #expect(path.cache.count == 1)
    }
    
    @Test
    func `A denied question gets the same NXDOMAIN with an empty cache`() throws {
        let path = Path()
        let query = try admitted()
        
        let reply = try #require(path.prepare(query, resolver: resolver, transport: .datagram, decision: decision(denying: "app.example")).reply)
        
        #expect(reply.wire == DNSBlockedResponse.nxdomain(answering: query))
        #expect(path.cache.count == 0)
    }
    
    // MARK: - Miss, store, alias
    
    @Test
    func `A miss forwards with a key, and the fresh answer is served and stored`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        
        let preparation = path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0)
        let key = try #require(preparation.forwardKey ?? nil)
        let reply = try path.complete(checked(query), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        
        #expect(reply.outcome == [.answered, .stored])
        #expect(try DNSMessage(wire: reply.wire).answers.count == 1)
        #expect(path.cache.count == 1)
    }
    
    @Test
    func `A fresh answer is stored even when its alias is blocked for this app, then served to an app that is allowed`() throws {
        let path = Path()
        let query = try admitted()
        let strict = try decision(denying: "blocked.wardaxis.test")
        let lenient = try decision()
        let answer = try checked(query, cnames: [blockedTarget])
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: strict, now: t0).forwardKey ?? nil)
        
        let first = path.complete(answer, key: key, answeredBy: resolver, query: query, decision: strict, now: t0)
        
        #expect(first.outcome == [.aliasBlocked, .stored])
        #expect(first.wire == DNSBlockedResponse.nxdomain(answering: query))
        #expect(path.cache.count == 1)
        
        let second = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: lenient, now: t0 + .seconds(10)).reply)
        #expect(second.outcome == [.answered, .cacheHit])
        let served = try DNSMessage(wire: second.wire)
        #expect(served.answers.map(\.ttl) == [50, 50])
        #expect(served.header.id == query.identity.id)
    }
    
    @Test
    func `A cache hit runs the alias check for the app that asks, so a stored alias cannot reach a denied app`() throws {
        let path = Path()
        let query = try admitted()
        let lenient = try decision()
        let strict = try decision(denying: "blocked.wardaxis.test")
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: lenient, now: t0).forwardKey ?? nil)
        _ = try path.complete(checked(query, cnames: [blockedTarget]), key: key, answeredBy: resolver, query: query, decision: lenient, now: t0)
        
        let blocked = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: strict, now: t0 + .seconds(5)).reply)
        
        #expect(blocked.outcome == .aliasBlocked)
        #expect(blocked.wire == DNSBlockedResponse.nxdomain(answering: query))
        #expect(path.cache.count == 1)
    }
    
    @Test
    func `A rule change applies to the next hit with no flush`() throws {
        let path = Path()
        let query = try admitted()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: decision(), now: t0).forwardKey ?? nil)
        _ = try path.complete(checked(query, cnames: [blockedTarget]), key: key, answeredBy: resolver, query: query, decision: decision(), now: t0)
        
        let before = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: decision(), now: t0 + .seconds(1)).reply)
        let after = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: decision(denying: "blocked.wardaxis.test"), now: t0 + .seconds(2)).reply)
        
        #expect(before.outcome == [.answered, .cacheHit])
        #expect(after.outcome == .aliasBlocked)
    }
    
    @Test
    func `An answer with more than 16 aliases is blocked and still stored`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        let chain = (0..<17).map { ["hop\($0)", "example"] }
        
        let reply = try path.complete(checked(query, cnames: chain), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        
        #expect(reply.outcome == [.aliasBlocked, .stored])
    }
    
    // MARK: - The policy in force when the answer arrives
    
    @Test
    func `A refused update between the query and its answer blocks the answer, which is still stored`() throws {
        let path = Path()
        let lifecycle = try running()
        let query = try admitted()
        let open = try #require(lifecycle.decision(for: .unknown))
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        
        lifecycle.update(refusedDocument)
        let reply = try path.complete(checked(query), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        
        #expect(!open.isCurrent)
        #expect(reply.outcome == [.policyChanged, .stored])
        #expect(reply.wire == DNSBlockedResponse.nxdomain(answering: query))
    }
    
    @Test
    func `A reset to the baseline between the query and its answer also blocks the answer`() throws {
        let path = Path()
        let lifecycle = try running()
        let query = try admitted()
        let open = try #require(lifecycle.decision(for: .unknown))
        lifecycle.update(.absent)
        
        let reply = try path.complete(checked(query), key: nil, answeredBy: resolver, query: query, decision: open, now: t0)
        
        #expect(reply.outcome == .policyChanged)
    }
    
    @Test
    func `A stop between the query and its answer blocks the answer`() throws {
        let path = Path()
        let lifecycle = try running()
        let query = try admitted()
        let open = try #require(lifecycle.decision(for: .unknown))
        
        lifecycle.stop()
        let reply = try path.complete(checked(query), key: nil, answeredBy: resolver, query: query, decision: open, now: t0)
        
        #expect(reply.outcome == .policyChanged)
        #expect(reply.wire == DNSBlockedResponse.nxdomain(answering: query))
    }
    
    @Test
    func `A saved update between the query and its answer leaves the aliases on the original snapshot`() throws {
        let path = Path()
        let lifecycle = try running(revision: 2)
        let query = try admitted()
        let open = try #require(lifecycle.decision(for: .unknown))
        
        try lifecycle.update(document(policy([denyHost("blocked.wardaxis.test")], revision: 3)))
        let reply = try path.complete(checked(query, cnames: [blockedTarget]), key: nil, answeredBy: resolver, query: query, decision: open, now: t0)
        
        #expect(open.isCurrent)
        #expect(reply.outcome == .answered)
        let later = try #require(lifecycle.decision(for: .unknown))
        #expect(try path.complete(checked(query, cnames: [blockedTarget]), key: nil, answeredBy: resolver, query: query, decision: later, now: t0).outcome == .aliasBlocked)
    }
    
    @Test
    func `The alias decisions of a current answer are still recorded for audit`() throws {
        let path = Path()
        let lifecycle = try running([denyHost("blocked.wardaxis.test")], mode: .audit)
        let query = try admitted()
        let open = try #require(lifecycle.decision(for: .unknown))
        
        let reply = try path.complete(checked(query, cnames: [blockedTarget]), key: nil, answeredBy: resolver, query: query, decision: open, now: t0)
        
        #expect(reply.outcome == .answered)
        #expect(try #require(lifecycle.auditBuffer).drain().verdicts.count == 1)
    }
    
    // MARK: - Fresh answers are capped like cached ones
    
    @Test
    func `A fresh answer with a TTL of 86,400 is served with 3,600, and the stored entry is unchanged`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        var wire = answerWire(["app", "example"], cnames: [["edge", "example"]], addresses: 1)
        let probe = try DNSMessage(wire: wire)
        for offset in probe.ttlOffsets {
            wire.writeTTL(86_400, at: offset)
        }
        let long = try DNSExchangeCheck.response(wire, to: query.identity)
        
        let reply = path.complete(long, key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        
        let served = try DNSMessage(wire: reply.wire)
        #expect(served.answers.map(\.ttl) == [3600, 3600])
        #expect(reply.outcome == [.answered, .stored])
        let cached = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0 + .seconds(10)).reply)
        #expect(try DNSMessage(wire: cached.wire).answers.map(\.ttl) == [3590, 3590])
    }
    
    @Test
    func `A fresh answer under the cap is served byte for byte`() throws {
        let path = Path()
        let query = try admitted()
        let answer = try checked(query, cnames: [["edge", "example"]])
        
        let reply = try path.complete(answer, key: nil, answeredBy: resolver, query: query, decision: decision(), now: t0)
        
        #expect(reply.wire == answer.wire)
    }
    
    // MARK: - Self-check
    
    @Test
    func `A cached answer that fails the self-check is evicted and the query goes upstream`() throws {
        let path = Path(selfCheck: { _, _ throws(DNSExchangeRejection) in throw .idMismatch })
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        _ = try path.complete(checked(query), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        #expect(path.cache.count == 1)
        
        let preparation = path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0 + .seconds(1))
        
        guard case .forward(let missKey, let rejection) = preparation else {
            Issue.record("A failed self-check must be a miss")
            return
        }
        #expect(missKey == key)
        #expect(rejection == .idMismatch)
        #expect(path.cache.count == 0)
    }
    
    // MARK: - AAAA (#32)
    
    @Test
    func `A fresh AAAA answer is served with its 16-byte address and stored, and the next AAAA query hits with its own ID and case`() throws {
        let path = Path()
        let first = try aaaaQuery(id: 0x1234)
        let open = try decision()
        let key = try #require(path.prepare(first, resolver: resolver, transport: .datagram, decision: open, now: t0).forwardKey ?? nil)
        
        let fresh = try path.complete(aaaaResponse(first), key: key, answeredBy: resolver, query: first, decision: open, now: t0)
        
        #expect(fresh.outcome == [.answered, .stored])
        let record = try #require(DNSMessage(wire: fresh.wire).answers.first)
        #expect(record.type == .aaaa)
        #expect(record.data == .aaaa(ipv6Value))
        #expect(Array(fresh.wire.suffix(16)) == ipv6Address)
        
        let second = try aaaaQuery(id: 0xBEEF, labels: ["ApP", "ExAmPlE"])
        let hit = try #require(path.prepare(second, resolver: resolver, transport: .datagram, decision: open, now: t0 + .seconds(10)).reply)
        
        #expect(hit.outcome == [.answered, .cacheHit])
        let served = try DNSMessage(wire: hit.wire)
        #expect(served.header.id == 0xBEEF)
        #expect(try question(of: hit.wire) == "ApP.ExAmPlE")
        #expect(served.answers.map(\.data) == [.aaaa(ipv6Value)])
        #expect(served.answers.map(\.ttl) == [50])
        #expect(Array(hit.wire.suffix(16)) == ipv6Address)
    }
    
    @Test
    func `A and AAAA for one name are separate entries and each query type hits only its own family`() throws {
        let path = Path()
        let open = try decision()
        let aQuery = try admitted()
        let aaaa = try aaaaQuery(id: 0x4321)
        
        // Nothing stored for the type asked: the A entry must not answer an AAAA query.
        let aKey = try #require(path.prepare(aQuery, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        _ = try path.complete(checked(aQuery), key: aKey, answeredBy: resolver, query: aQuery, decision: open, now: t0)
        let miss = path.prepare(aaaa, resolver: resolver, transport: .stream, decision: open, now: t0 + .seconds(1))
        #expect(miss.reply == nil)
        let aaaaKey = try #require(miss.forwardKey ?? nil)
        #expect(aaaaKey != aKey)
        _ = try path.complete(aaaaResponse(aaaa), key: aaaaKey, answeredBy: resolver, query: aaaa, decision: open, now: t0 + .seconds(1))
        #expect(path.cache.count == 2)
        
        let aHit = try #require(path.prepare(aQuery, resolver: resolver, transport: .stream, decision: open, now: t0 + .seconds(2)).reply)
        let aaaaHit = try #require(path.prepare(aaaa, resolver: resolver, transport: .stream, decision: open, now: t0 + .seconds(2)).reply)
        
        #expect(try DNSMessage(wire: aHit.wire).answers.map(\.data) == [.a(0xC0000201)])
        #expect(try DNSMessage(wire: aaaaHit.wire).answers.map(\.data) == [.aaaa(ipv6Value)])
    }
    
    @Test
    func `An A record in the answer to an AAAA query is refused before the path could store or serve it`() throws {
        let path = Path()
        let aaaa = try aaaaQuery(id: 0x1234)
        var wire: [UInt8] = [0x12, 0x34, 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0]
        wire += wireName(question) + [0, 28, 0, 1]
        wire += [0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 192, 0, 2, 1]
        
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try DNSExchangeCheck.response(wire, to: aaaa.identity)
        }
        #expect(path.cache.count == 0)
    }
    
    // MARK: - Bypass
    
    @Test
    func `A query whose identity is already open bypasses the cache and is not stored`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        _ = try path.complete(checked(query), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        
        let preparation = path.prepare(query, resolver: resolver, transport: .stream, decision: open, identityIsOpen: true, now: t0 + .seconds(1))
        
        #expect(preparation.reply == nil)
        #expect(preparation.forwardKey == .some(nil))
        let reply = try path.complete(checked(query), key: nil, answeredBy: resolver, query: query, decision: open, now: t0)
        #expect(reply.outcome == .answered)
        #expect(path.cache.count == 1)
    }
    
    @Test
    func `A query for ANY has no key, so nothing is read or stored`() throws {
        let path = Path()
        let query = try admitted(type: 255)
        
        let preparation = try path.prepare(query, resolver: resolver, transport: .stream, decision: decision(), now: t0)
        
        #expect(preparation.forwardKey == .some(nil))
        #expect(path.cache.count == 0)
    }
    
    @Test
    func `Another resolver never gets the answer of the first`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        _ = try path.complete(checked(query), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        
        let preparation = path.prepare(query, resolver: "resolver-b", transport: .stream, decision: open, now: t0 + .seconds(1))
        
        #expect(preparation.reply == nil)
    }
    
    // MARK: - Lifetime
    
    @Test
    func `removeAll leaves every query to go upstream`() throws {
        let path = Path()
        let query = try admitted()
        let open = try decision()
        let key = try #require(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0).forwardKey ?? nil)
        _ = try path.complete(checked(query), key: key, answeredBy: resolver, query: query, decision: open, now: t0)
        
        path.removeAll()
        
        #expect(path.prepare(query, resolver: resolver, transport: .stream, decision: open, now: t0 + .seconds(1)).reply == nil)
    }
}
