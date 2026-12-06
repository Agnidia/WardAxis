//
//  DNSHostConversionTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
import WardAxisCore
import WardAxisCoreSynthetic
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private func labels(_ names: String...) -> [[UInt8]] {
    names.map { Array($0.utf8) }
}

private func label(_ byte: Character, count: Int) -> [UInt8] {
    [UInt8](repeating: byte.asciiValue ?? 0x61, count: count)
}

/// The host a conversion produced, or `nil` for `unknown` and for `.known(nil)`.
private func convertedHost(_ name: [[UInt8]]) -> FlowHost? {
    guard case .known(let host) = FlowHost.observed(dnsLabels: name) else {
        return nil
    }
    return host
}

private func denyPolicy(_ hosts: [String], action: PolicyAction = .deny, defaultAction: PolicyAction = .allow) -> SecurityPolicy {
    SecurityPolicy(
        identifier: "dns",
        revision: 2,
        mode: .enforce,
        defaultAction: defaultAction,
        rules: [.fixture(action, match: PolicyMatch(destinationHosts: hosts))]
    )
}

/// What a DNS query presents to policy: only the host is known (ADR 0033 D3).
private func lookup(_ host: Observed<FlowHost?>) -> PolicyFlow {
    PolicyFlow(host: host, address: .known(nil), transport: .known(nil), port: .known(nil))
}

/// TB10: a DNS label is any byte string, so the converter reads the labels before it joins them.
@Suite("DNS host conversion")
struct DNSHostConversionTests {
    // MARK: - Folding and bounds
    
    @Test
    func `Case is folded and labels are joined`() {
        #expect(FlowHost.observed(dnsLabels: labels("WWW", "Example", "COM")) == FlowHost(normalizing: "www.example.com").map { .known($0) })
        #expect(convertedHost(labels("wWw", "ExAmPlE", "cOm"))?.name == "www.example.com")
    }
    
    @Test
    func `The root name is unknown`() {
        #expect(FlowHost.observed(dnsLabels: []) == .unknown)
    }
    
    @Test(arguments: [
        [Array("a.b".utf8), Array("example".utf8)],
        [[0x61, 0xC3, 0xBC], Array("example".utf8)],
        [[], Array("example".utf8)],
        [Array(repeating: UInt8(ascii: "a"), count: 64), Array("example".utf8)],
        [Array("a b".utf8), Array("example".utf8)]
    ])
    func `A label that is not a letter, digit, hyphen or underscore string is unknown`(name: [[UInt8]]) {
        #expect(FlowHost.observed(dnsLabels: name) == .unknown)
    }
    
    @Test
    func `An empty label is unknown wherever it sits`() {
        #expect(FlowHost.observed(dnsLabels: [[], Array("example".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [Array("www".utf8), [], Array("example".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [Array("www".utf8), Array("example".utf8), []]) == .unknown)
    }
    
    @Test
    func `A 63-byte label is a host and a 64-byte label is unknown`() {
        let longest = label("a", count: 63)
        let tooLong = label("a", count: 64)
        
        #expect(convertedHost([longest, Array("example".utf8)])?.name == String(decoding: longest, as: UTF8.self) + ".example")
        #expect(FlowHost.observed(dnsLabels: [tooLong, Array("example".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [Array("www".utf8), tooLong]) == .unknown)
    }
    
    @Test
    func `A name of 253 bytes is a host and one of 254 bytes is unknown`() {
        // 63 + 63 + 63 + 61 bytes and three dots make 253.
        let atBound = [label("a", count: 63), label("b", count: 63), label("c", count: 63), label("d", count: 61)]
        let overBound = [label("a", count: 63), label("b", count: 63), label("c", count: 63), label("d", count: 62)]
        
        #expect(convertedHost(atBound)?.name.utf8.count == SchemaLimits.maximumHostNameLength)
        #expect(FlowHost.observed(dnsLabels: overBound) == .unknown)
    }
    
    @Test
    func `A name over 253 bytes is unknown`() {
        let label = String(repeating: "a", count: 63)
        #expect(FlowHost.observed(dnsLabels: labels(label, label, label, label)) == .unknown)
    }
    
    @Test
    func `A name of many one-byte labels is bounded by the joined length`() {
        // 127 one-byte labels join to 253 bytes, and a 255-byte wire name holds no more.
        let most = [[UInt8]](repeating: [UInt8(ascii: "a")], count: 127)
        let tooMany = [[UInt8]](repeating: [UInt8(ascii: "a")], count: 128)
        
        #expect(convertedHost(most)?.name.utf8.count == SchemaLimits.maximumHostNameLength)
        #expect(FlowHost.observed(dnsLabels: tooMany) == .unknown)
    }
    
    // MARK: - Bytes outside the hostname alphabet
    
    @Test
    func `A label that holds a dot is never read as two labels`() {
        #expect(FlowHost.observed(dnsLabels: [Array("ads.example".utf8), Array("test".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [[0x2E], Array("example".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [Array("ads".utf8) + [0x2E], Array("example".utf8)]) == .unknown)
    }
    
    @Test
    func `A name that holds a literal dot never matches the host rule of its two-label spelling`() throws {
        let store = try PolicySnapshotStore.published(denyPolicy(["ads.example.test"]))
        let dotted = FlowHost.observed(dnsLabels: [Array("ads.example".utf8), Array("test".utf8)])
        
        // Unknown, not the host "ads.example.test": a deny rule applies by its fail-closed action, not by a match.
        #expect(dotted == .unknown)
        #expect(store.decide(lookup(dotted)).appliedAction == .deny)
    }
    
    @Test
    func `A raw non-ASCII byte is unknown and never maps through IDNA`() {
        #expect(FlowHost.observed(dnsLabels: [Array("ü".utf8), Array("example".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [Array("bücher".utf8), Array("example".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [[0xFF], Array("example".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [[0x80], Array("example".utf8)]) == .unknown)
    }
    
    @Test(arguments: [UInt8(0x00), 0x20, 0x2A, 0x2F, 0x3A, 0x40, 0x5B, 0x5C, 0x7F, 0x0A])
    func `A space, NUL, asterisk or other punctuation byte is unknown`(byte: UInt8) {
        #expect(FlowHost.observed(dnsLabels: [[0x61, byte, 0x62], Array("example".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [[byte], Array("example".utf8)]) == .unknown)
    }
    
    @Test
    func `A wildcard label from the wire is a byte, not a pattern`() {
        #expect(FlowHost.observed(dnsLabels: labels("*", "example", "test")) == .unknown)
    }
    
    @Test(arguments: ["-a", "a-", "-"])
    func `A label that starts or ends with a hyphen is unknown`(bad: String) {
        #expect(FlowHost.observed(dnsLabels: labels(bad, "example")) == .unknown)
    }
    
    @Test
    func `Hyphens inside a label and digits are hosts`() {
        #expect(convertedHost(labels("a-b", "x1", "example"))?.name == "a-b.x1.example")
        #expect(convertedHost(labels("1password", "com"))?.name == "1password.com")
    }
    
    // MARK: - IDNA A-labels
    
    @Test
    func `An A-label must round-trip`() {
        #expect(FlowHost.observed(dnsLabels: labels("xn--bcher-kva", "example")) != .unknown)
        #expect(FlowHost.observed(dnsLabels: labels("xn--zz", "example")) == .unknown)
    }
    
    @Test
    func `A valid A-label is a known host and keeps its bytes`() {
        #expect(convertedHost(labels("xn--bcher-kva", "example"))?.name == "xn--bcher-kva.example")
        #expect(convertedHost(labels("XN--BCHER-KVA", "Example"))?.name == "xn--bcher-kva.example")
    }
    
    @Test(arguments: ["xn--", "xn--zz", "xn--a", "xn---", "xn--zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"])
    func `An A-label that is not valid Punycode is unknown`(bad: String) {
        #expect(FlowHost.observed(dnsLabels: labels(bad, "example")) == .unknown)
        #expect(FlowHost.observed(dnsLabels: labels("www", bad)) == .unknown)
    }
    
    @Test(arguments: [("ß", "xn--zca"), ("ς", "xn--3xa"), ("a\u{200D}", "xn--a-ugn")])
    func `An A-label that decodes to a deviation character is unknown`(character: String, aLabel: String) {
        // UTS 46 transitional and nontransitional processing map these differently (ADR 0017 D1).
        #expect(FlowHost.observed(dnsLabels: labels(aLabel, "example")) == .unknown, "\(character)")
    }
    
    @Test
    func `An A-label that holds an underscore is unknown`() {
        #expect(FlowHost.observed(dnsLabels: labels("xn--_", "example")) == .unknown)
        #expect(FlowHost.observed(dnsLabels: labels("xn--bcher-kva_", "example")) == .unknown)
        #expect(FlowHost.observed(dnsLabels: labels("_xn--bcher-kva", "example")) != .unknown)
    }
    
    // MARK: - IP literals
    
    @Test
    func `An IP literal is not a host`() {
        #expect(FlowHost.observed(dnsLabels: labels("1", "2", "3", "4")) == .known(nil))
    }
    
    @Test
    func `A reverse lookup name is a host and an IPv4-shaped one is not`() {
        #expect(convertedHost(labels("4", "3", "2", "1", "in-addr", "arpa"))?.name == "4.3.2.1.in-addr.arpa")
        #expect(FlowHost.observed(dnsLabels: labels("255", "255", "255", "255")) == .known(nil))
    }
    
    @Test(arguments: [
        ["127", "1"], ["0x7f", "0", "0", "1"], ["010", "0", "0", "1"], ["999", "0", "0", "1"], ["1", "2", "3", "256"], ["1", "2", "3"], ["1"]
    ])
    func `A numeric or non-canonical IPv4 shape is unknown, not a host`(name: [String]) {
        #expect(FlowHost.observed(dnsLabels: name.map { Array($0.utf8) }) == .unknown)
    }
    
    @Test
    func `An IPv6 literal cannot be built from labels because the colon is refused`() {
        #expect(FlowHost.observed(dnsLabels: [Array("::1".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [Array("2001:db8::1".utf8)]) == .unknown)
        #expect(FlowHost.observed(dnsLabels: [Array("[::1]".utf8)]) == .unknown)
    }
    
    // MARK: - Underscore names (ADR 0033 D2)
    
    @Test
    func `An underscore label matches a wildcard on the label boundary and no exact rule can name it`() {
        guard case .known(let converted) = FlowHost.observed(dnsLabels: labels("_dmarc", "ads", "example")),
              let host = converted
        else {
            Issue.record("Expected a known host")
            return
        }
        #expect(host.matches("*.ads.example"))
        #expect(!host.matches("ads.example"))
        // A validated pattern holds no underscore, so no exact rule can name this host.
        #expect(!FieldRules.isHostPattern("_dmarc.ads.example"))
    }
    
    @Test
    func `An underscore name matches a wildcard that stops at the apex and never an exact rule`() throws {
        let host = try #require(convertedHost(labels("_dmarc", "ads", "example")))
        
        #expect(host.matches("*.example"))
        #expect(host.matches("*.ads.example"))
        #expect(!host.matches("ads.example"))
        #expect(!host.matches("example"))
        #expect(!host.matches("dmarc.ads.example"))
        let apex = try #require(convertedHost(labels("ads", "example")))
        #expect(!apex.matches("*.ads.example"))
    }
    
    @Test
    func `A policy with an underscore host pattern is refused, so no rule can name an underscore host`() {
        #expect(throws: PolicyPublishError.self) {
            try PolicySnapshotStore().publish(denyPolicy(["_dmarc.ads.example"]))
        }
        #expect(throws: PolicyPublishError.self) {
            try PolicySnapshotStore().publish(denyPolicy(["*._tcp.example"]))
        }
    }
    
    @Test
    func `A deny rule for the apex does not block the underscore lookups below it`() throws {
        let store = try PolicySnapshotStore.published(denyPolicy(["ads.example"]))
        let dmarc = FlowHost.observed(dnsLabels: labels("_dmarc", "ads", "example"))
        
        #expect(dmarc != .unknown)
        #expect(store.decide(lookup(dmarc)).appliedAction == .allow)
        #expect(store.decide(lookup(FlowHost.observed(dnsLabels: labels("ads", "example")))).appliedAction == .deny)
    }
    
    @Test
    func `A wildcard deny rule blocks the underscore lookups below the apex but not the apex`() throws {
        let store = try PolicySnapshotStore.published(denyPolicy(["*.ads.example"]))
        
        #expect(store.decide(lookup(FlowHost.observed(dnsLabels: labels("_dmarc", "ads", "example")))).appliedAction == .deny)
        #expect(store.decide(lookup(FlowHost.observed(dnsLabels: labels("_sip", "_tcp", "ads", "example")))).appliedAction == .deny)
        #expect(store.decide(lookup(FlowHost.observed(dnsLabels: labels("ads", "example")))).appliedAction == .allow)
        #expect(store.decide(lookup(FlowHost.observed(dnsLabels: labels("_dmarc", "other", "example")))).appliedAction == .allow)
    }
    
    @Test
    func `A bare underscore label and underscore-only labels convert`() {
        #expect(convertedHost(labels("_", "example"))?.name == "_.example")
        #expect(convertedHost(labels("__", "example"))?.name == "__.example")
        #expect(convertedHost(labels("_a-b", "example"))?.name == "_a-b.example")
    }
    
    // MARK: - Through the rule engine
    
    @Test
    func `An unknown DNS host applies a deny rule`() throws {
        let unknown = FlowHost.observed(dnsLabels: [Array("a.b".utf8), Array("example".utf8)])
        let store = try PolicySnapshotStore.published(denyPolicy(["blocked.example"], action: .deny, defaultAction: .allow))
        
        #expect(unknown == .unknown)
        #expect(store.decide(lookup(unknown)).appliedAction == .deny)
    }
    
    @Test
    func `An unknown DNS host never applies an allow rule`() throws {
        let unknown = FlowHost.observed(dnsLabels: [Array("a.b".utf8), Array("example".utf8)])
        let store = try PolicySnapshotStore.published(denyPolicy(["allowed.example"], action: .allow, defaultAction: .deny))
        
        let verdict = store.decide(lookup(unknown))
        
        #expect(verdict.appliedAction == .deny)
        #expect(verdict.decision.ruleIdentifier == nil)
    }
    
    @Test
    func `Evaluating the host criterion on an unknown host is unknown and applies by action`() {
        let match = PolicyMatch(destinationHosts: ["blocked.example"])
        
        #expect(match.evaluateHost(.unknown) == .unknown)
        #expect(PolicyRule.fixture(.deny, match: match).hostApplies(to: .unknown))
        #expect(!PolicyRule.fixture(.allow, match: match).hostApplies(to: .unknown))
    }
    
    @Test
    func `A name with no host is not matched by a host rule`() {
        let match = PolicyMatch(destinationHosts: ["blocked.example"])
        let literal = FlowHost.observed(dnsLabels: labels("1", "2", "3", "4"))
        
        #expect(literal == .known(nil))
        #expect(match.evaluateHost(literal) == .noMatch)
    }
    
    // MARK: - Properties
    
    private static let seeds: [UInt64] = [1, 7, 42, 0xDEADBEEF]
    private static let caseCount = 2000
    
    /// Mostly valid bytes, so the property reaches the `known` outcome, and the bytes that must be refused.
    private static let alphabet: [UInt8] = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_".utf8)
    private static let hostile: [UInt8] = [0x00, 0x20, 0x2A, 0x2E, 0x3A, 0x7F, 0x80, 0xC3, 0xBC, 0xFF]
    
    private static func randomLabel(using random: inout SeededGenerator) -> [UInt8] {
        let length = switch random.next(below: 10) {
        case 0: 0
        case 1: 60 + random.next(below: 8)
        default: 1 + random.next(below: 12)
        }
        return (0..<length).map { _ in
            random.next(below: 40) == 0 ? hostile[random.next(below: hostile.count)] : alphabet[random.next(below: alphabet.count)]
        }
    }
    
    private static func randomName(using random: inout SeededGenerator) -> [[UInt8]] {
        (0..<random.next(below: 8)).map { _ in randomLabel(using: &random) }
    }
    
    @Test(arguments: seeds)
    func `Random labels never trap and a known host round-trips through the policy normalizer`(seed: UInt64) {
        var random = SeededGenerator(seed: seed)
        var knownHosts = 0
        for index in 0..<Self.caseCount {
            let name = Self.randomName(using: &random)
            guard case .known(let converted) = FlowHost.observed(dnsLabels: name), let host = converted else {
                continue
            }
            knownHosts += 1
            #expect(host.name.utf8.count <= SchemaLimits.maximumHostNameLength, "seed \(seed), case \(index)")
            #expect(!host.name.utf8.contains(where: { ASCII.uppercaseLetters.contains($0) }), "seed \(seed), case \(index)")
            if host.name.utf8.contains(UInt8(ascii: "_")) {
                // Only this converter can name such a host: the policy normalizer refuses it.
                #expect(FlowHost(normalizing: host.name) == nil, "seed \(seed), case \(index)")
            } else {
                #expect(FlowHost(normalizing: host.name) == host, "seed \(seed), case \(index)")
            }
        }
        #expect(knownHosts > 0, "seed \(seed) produced no known host, so the round trip was never checked")
    }
    
    @Test(arguments: seeds)
    func `A name that holds a refused byte or an empty or long label is never a host`(seed: UInt64) {
        var random = SeededGenerator(seed: seed)
        for index in 0..<Self.caseCount {
            let name = Self.randomName(using: &random)
            let refused = name.contains { label in
                label.isEmpty || label.count > SchemaLimits.maximumHostLabelLength || label.contains { Self.hostile.contains($0) }
            }
            if refused || name.isEmpty {
                #expect(FlowHost.observed(dnsLabels: name) == .unknown, "seed \(seed), case \(index)")
            }
        }
    }
    
    @Test(arguments: seeds)
    func `The converter is case-insensitive`(seed: UInt64) {
        var random = SeededGenerator(seed: seed)
        for index in 0..<Self.caseCount {
            let name = Self.randomName(using: &random)
            let lowered = name.map { $0.map { ASCII.uppercaseLetters.contains($0) ? $0 | 0x20 : $0 } }
            #expect(FlowHost.observed(dnsLabels: name) == FlowHost.observed(dnsLabels: lowered), "seed \(seed), case \(index)")
        }
    }
}
