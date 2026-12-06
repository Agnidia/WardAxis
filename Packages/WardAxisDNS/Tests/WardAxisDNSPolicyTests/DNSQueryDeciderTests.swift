//
//  DNSQueryDeciderTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisDNS
import WardAxisPolicy
@testable import WardAxisDNSPolicy

let curlIdentity = ApplicationIdentity(signingIdentifier: "com.apple.curl", teamIdentifier: nil, isPlatformBinary: true, bundleIdentifier: nil)
let safariIdentity = ApplicationIdentity(signingIdentifier: "com.apple.Safari", teamIdentifier: nil, isPlatformBinary: true, bundleIdentifier: "com.apple.Safari")
let curlApplication = FlowApplication(curlIdentity)
let safariApplication = FlowApplication(safariIdentity)

let curlMatcher = ApplicationMatcher(signingIdentifier: "com.apple.curl", teamIdentifier: nil, isPlatformBinary: true)

/// A standard query of one question, every label as raw bytes, so a test can build a name no resolver would send.
func query(_ labels: [String], type: UInt16 = 1) throws -> DNSMessage {
    try DNSMessage(wire: queryWire(labels.map { Array($0.utf8) }, type: type))
}

func queryWire(_ labels: [[UInt8]], type: UInt16 = 1) -> [UInt8] {
    var wire: [UInt8] = [0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    for label in labels {
        wire.append(UInt8(label.count))
        wire.append(contentsOf: label)
    }
    wire += [0, UInt8(type >> 8), UInt8(type & 0xFF), 0, 1]
    return wire
}

func rule(
    _ action: PolicyAction,
    match: PolicyMatch,
    identifier: String = "rule",
    audit: Bool = false,
    enabled: Bool = true
) -> PolicyRule {
    PolicyRule(identifier: identifier, priority: 100, enabled: enabled, audit: audit, action: action, match: match)
}

func policy(
    _ rules: [PolicyRule],
    mode: PolicyMode = .enforce,
    defaultAction: PolicyAction = .allow,
    revision: Int64 = 2
) -> SecurityPolicy {
    SecurityPolicy(identifier: "dns-test", revision: revision, mode: mode, defaultAction: defaultAction, rules: rules)
}

func decider(_ policy: SecurityPolicy) throws -> DNSQueryDecider {
    let decider = DNSQueryDecider()
    try decider.store.publish(policy)
    return decider
}

func denyHost(_ pattern: String, identifier: String = "deny-host") -> PolicyRule {
    rule(.deny, match: PolicyMatch(destinationHosts: [pattern]), identifier: identifier)
}

extension DNSQueryVerdict {
    var isBlock: Bool {
        if case .block = self {
            return true
        }
        return false
    }
    
    var isForward: Bool {
        if case .forward = self {
            return true
        }
        return false
    }
}

/// TB10: every query is decided on the name the resolver would get, never on a name a mapping produced.
@Suite("DNS query decider")
struct DNSQueryDeciderTests {
    // MARK: - Acceptance (ticket #30)
    
    @Test
    func `A query for a denied name is blocked and another is forwarded`() throws {
        let decider = try decider(policy([denyHost("blocked.example")]))
        
        #expect(try decider.decide(query(["Blocked", "EXAMPLE"]), application: .unknown).isBlock)
        #expect(try decider.decide(query(["allowed", "example"]), application: .unknown).isForward)
    }
    
    @Test
    func `Given a blocked domain, when it is queried, then the verdict is block, and example.com is forwarded`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        
        let blocked = try decider.decide(query(["blocked", "wardaxis", "test"]), application: .unknown)
        let forwarded = try decider.decide(query(["example", "com"]), application: .unknown)
        
        #expect(blocked.isBlock)
        #expect(blocked.policyVerdict.decision.ruleIdentifier == "deny-host")
        #expect(blocked.policyVerdict.appliedAction == .deny)
        #expect(forwarded.isForward)
        #expect(forwarded.policyVerdict.appliedAction == .allow)
    }
    
    @Test
    func `The verdict names the policy and its revision`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")], revision: 7))
        
        let verdict = try decider.decide(query(["blocked", "wardaxis", "test"]), application: .unknown).policyVerdict
        
        #expect(verdict.policyIdentifier == "dns-test")
        #expect(verdict.revision == 7)
    }
    
    // MARK: - Host matching
    
    @Test
    func `A wildcard deny blocks every name below the apex but not the apex`() throws {
        let decider = try decider(policy([denyHost("*.wardaxis.test")]))
        
        #expect(try decider.decide(query(["a", "wardaxis", "test"]), application: .unknown).isBlock)
        #expect(try decider.decide(query(["a", "b", "wardaxis", "test"]), application: .unknown).isBlock)
        #expect(try decider.decide(query(["wardaxis", "test"]), application: .unknown).isForward)
        #expect(try decider.decide(query(["xwardaxis", "test"]), application: .unknown).isForward)
        #expect(try decider.decide(query(["a", "xwardaxis", "test"]), application: .unknown).isForward)
    }
    
    @Test(arguments: ["BLOCKED.wardaxis.TEST", "Blocked.WardAxis.Test", "blocked.wardaxis.test", "bLoCkEd.WARDAXIS.test"])
    func `A case variant of a denied name is blocked`(name: String) throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        
        #expect(try decider.decide(query(name.split(separator: ".").map(String.init)), application: .unknown).isBlock)
    }
    
    @Test
    func `An underscore name is blocked by a wildcard only, never by the exact rule`() throws {
        let exact = try decider(policy([denyHost("blocked.wardaxis.test")]))
        let wildcard = try decider(policy([denyHost("*.blocked.wardaxis.test")]))
        let name = ["_x", "blocked", "wardaxis", "test"]
        
        #expect(try exact.decide(query(name), application: .unknown).isForward)
        #expect(try wildcard.decide(query(name), application: .unknown).isBlock)
        #expect(try wildcard.decide(query(["blocked", "wardaxis", "test"]), application: .unknown).isForward)
    }
    
    @Test
    func `An SRV, DKIM or DMARC lookup is not blocked by an unrelated host deny rule`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        
        #expect(try decider.decide(query(["_sip", "_tcp", "example", "com"], type: 33), application: .unknown).isForward)
        #expect(try decider.decide(query(["_dmarc", "example", "com"], type: 16), application: .unknown).isForward)
        #expect(try decider.decide(query(["sel", "_domainkey", "example", "com"], type: 16), application: .unknown).isForward)
    }
    
    @Test(arguments: [UInt16(1), 28, 16, 65, 33, 255, 12])
    func `The record type does not change the verdict`(type: UInt16) throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        
        #expect(try decider.decide(query(["blocked", "wardaxis", "test"], type: type), application: .unknown).isBlock)
        #expect(try decider.decide(query(["example", "com"], type: type), application: .unknown).isForward)
    }
    
    @Test
    func `An IP-literal name has no host, so a host deny rule does not block it`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        
        #expect(try decider.decide(query(["1", "2", "3", "4"]), application: .unknown).isForward)
    }
    
    @Test
    func `An unrelated host rule with a deny default blocks what no rule allows`() throws {
        let allowOnly = rule(.allow, match: PolicyMatch(destinationHosts: ["allowed.wardaxis.test"]), identifier: "allow-host")
        let decider = try decider(policy([allowOnly], defaultAction: .deny))
        
        #expect(try decider.decide(query(["allowed", "wardaxis", "test"]), application: .unknown).isForward)
        #expect(try decider.decide(query(["other", "wardaxis", "test"]), application: .unknown).isBlock)
    }
    
    @Test
    func `A disabled deny rule blocks nothing`() throws {
        let disabled = rule(.deny, match: PolicyMatch(destinationHosts: ["blocked.wardaxis.test"]), enabled: false)
        let decider = try decider(policy([disabled]))
        
        #expect(try decider.decide(query(["blocked", "wardaxis", "test"]), application: .unknown).isForward)
    }
    
    // MARK: - Names that are not hosts (N1)
    
    @Test
    func `A name with a dot inside a label is unknown, so a host deny rule blocks it`() throws {
        let decider = try decider(policy([denyHost("ads.example")]))
        
        #expect(try decider.decide(query(["ads.example"]), application: .unknown).isBlock)
        #expect(try decider.decide(query(["a.b", "example"]), application: .unknown).isBlock)
    }
    
    @Test
    func `A name with a raw non-ASCII byte is unknown, so a host deny rule blocks it`() throws {
        let decider = try decider(policy([denyHost("ads.example")]))
        
        #expect(try decider.decide(query(["ünïcode", "example"]), application: .unknown).isBlock)
        #expect(try DNSMessage(wire: queryWire([[0xFF, 0xFE], Array("example".utf8)])).question != nil)
        #expect(try decider.decide(DNSMessage(wire: queryWire([[0xFF, 0xFE], Array("example".utf8)])), application: .unknown).isBlock)
    }
    
    @Test
    func `An unknown name with only allow rules falls to the default action`() throws {
        let allowOnly = rule(.allow, match: PolicyMatch(destinationHosts: ["allowed.example"]), identifier: "allow-host")
        let dotted = try query(["a.b", "example"])
        
        let denyDefault = try decider(policy([allowOnly], defaultAction: .deny)).decide(dotted, application: .unknown)
        let allowDefault = try decider(policy([allowOnly], defaultAction: .allow)).decide(dotted, application: .unknown)
        
        #expect(denyDefault.isBlock)
        #expect(denyDefault.policyVerdict.decision.ruleIdentifier == nil)
        #expect(allowDefault.isForward)
        #expect(allowDefault.policyVerdict.decision.ruleIdentifier == nil)
    }
    
    @Test
    func `A message without a question reads as an unknown host`() throws {
        let header = try DNSMessage(wire: [0x12, 0x34, 0x01, 0x00, 0, 0, 0, 0, 0, 0, 0, 0])
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        
        #expect(header.question == nil)
        #expect(decider.decide(header, application: .unknown).isBlock)
    }
    
    // MARK: - Criteria a query cannot satisfy (N4)
    
    private static let criteriaOfConnections: [PolicyMatch] = [
        PolicyMatch(destinationPorts: [PortRange(first: 53, last: 53)]),
        PolicyMatch(destinationPorts: [PortRange(first: 1, last: 65_535)]),
        PolicyMatch(transport: .udp),
        PolicyMatch(transport: .tcp),
        PolicyMatch(destinationNetworks: ["0.0.0.0/0"]),
        PolicyMatch(destinationNetworks: ["10.0.0.0/8", "2001:db8::/32"]),
        PolicyMatch(destinationHosts: ["blocked.wardaxis.test"], destinationPorts: [PortRange(first: 443, last: 443)]),
        PolicyMatch(destinationHosts: ["blocked.wardaxis.test"], transport: .tcp),
        PolicyMatch(destinationHosts: ["blocked.wardaxis.test"], destinationNetworks: ["192.0.2.0/24"])
    ]
    
    @Test(arguments: criteriaOfConnections)
    func `A deny rule that names only a port, a transport or a network does not block a lookup`(match: PolicyMatch) throws {
        let decider = try decider(policy([rule(.deny, match: match)]))
        
        #expect(try decider.decide(query(["blocked", "wardaxis", "test"]), application: .unknown).isForward)
        #expect(try decider.decide(query(["example", "com"]), application: .unknown).isForward)
        #expect(try decider.decide(query(["a.b", "example"]), application: .unknown).isForward)
    }
    
    // MARK: - The application (D3)
    
    @Test
    func `A deny rule with an application criterion and an unknown application blocks`() throws {
        let denyCurl = rule(.deny, match: PolicyMatch(application: curlMatcher), identifier: "deny-curl")
        let decider = try decider(policy([denyCurl]))
        
        let verdict = try decider.decide(query(["example", "com"]), application: .unknown)
        
        #expect(verdict.isBlock)
        #expect(verdict.policyVerdict.decision.ruleIdentifier == "deny-curl")
    }
    
    @Test(arguments: [
        FlowApplication.unknown,
        FlowApplication(signingIdentifier: .known("com.apple.curl"), team: .unknown, bundleIdentifier: .unknown),
        FlowApplication(signingIdentifier: .unknown, team: .known(.platformBinary), bundleIdentifier: .known(nil))
    ])
    func `An application with an unknown field never matches an allow, so the deny rule blocks`(application: FlowApplication) throws {
        let denyCurl = rule(.deny, match: PolicyMatch(application: curlMatcher), identifier: "deny-curl")
        let decider = try decider(policy([denyCurl]))
        
        #expect(try decider.decide(query(["example", "com"]), application: application).isBlock)
    }
    
    @Test
    func `The decider decides on the application it is given, with no resolver of its own`() throws {
        let denyCurl = rule(.deny, match: PolicyMatch(application: curlMatcher), identifier: "deny-curl")
        let decider = try decider(policy([denyCurl]))
        let name = try query(["example", "com"])
        
        #expect(decider.decide(name, application: curlApplication).isBlock)
        #expect(decider.decide(name, application: safariApplication).isForward)
        #expect(decider.decide(name, application: .unknown).isBlock)
        #expect(decider.decide(name, application: curlApplication) == decider.decide(name, application: curlApplication))
    }
    
    @Test
    func `A deny rule for an application blocks that application and not another`() throws {
        let denyCurl = rule(.deny, match: PolicyMatch(application: curlMatcher), identifier: "deny-curl")
        let decider = try decider(policy([denyCurl]))
        
        #expect(try decider.decide(query(["example", "com"]), application: curlApplication).isBlock)
        #expect(try decider.decide(query(["example", "com"]), application: safariApplication).isForward)
    }
    
    @Test
    func `An allow rule with an application criterion does not apply to an unknown application`() throws {
        let allowCurl = rule(.allow, match: PolicyMatch(application: curlMatcher), identifier: "allow-curl")
        let decider = try decider(policy([allowCurl], defaultAction: .deny))
        
        let withoutToken = try decider.decide(query(["example", "com"]), application: .unknown)
        let withToken = try decider.decide(query(["example", "com"]), application: curlApplication)
        
        #expect(withoutToken.isBlock)
        #expect(withoutToken.policyVerdict.decision.ruleIdentifier == nil)
        #expect(withToken.isForward)
        #expect(withToken.policyVerdict.decision.ruleIdentifier == "allow-curl")
    }
    
    @Test
    func `A deny rule for a host and an application needs both`() throws {
        let both = rule(.deny, match: PolicyMatch(application: curlMatcher, destinationHosts: ["blocked.wardaxis.test"]), identifier: "deny-both")
        let decider = try decider(policy([both]))
        
        #expect(try decider.decide(query(["blocked", "wardaxis", "test"]), application: curlApplication).isBlock)
        #expect(try decider.decide(query(["blocked", "wardaxis", "test"]), application: safariApplication).isForward)
        #expect(try decider.decide(query(["example", "com"]), application: curlApplication).isForward)
    }
    
    // MARK: - Audit (ADR 0023)
    
    @Test
    func `An audit-mode policy forwards a denied query and records the verdict`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")], mode: .audit))
        
        let verdict = try decider.decide(query(["blocked", "wardaxis", "test"]), application: .unknown)
        let drain = decider.auditBuffer.drain()
        
        #expect(verdict.isForward)
        #expect(verdict.policyVerdict.isAuditOnly)
        #expect(verdict.policyVerdict.decision.action == .deny)
        #expect(drain.verdicts == [verdict.policyVerdict])
        #expect(drain.dropped == 0)
    }
    
    @Test
    func `An audit-mode policy records only the queries it would have denied`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")], mode: .audit))
        
        _ = try decider.decide(query(["example", "com"]), application: .unknown)
        
        #expect(decider.auditBuffer.drain().verdicts.isEmpty)
    }
    
    @Test
    func `An audit rule in an enforce policy forwards and records, and an enforced rule still blocks`() throws {
        let auditing = rule(.deny, match: PolicyMatch(destinationHosts: ["watched.wardaxis.test"]), identifier: "watch", audit: true)
        let enforcing = denyHost("blocked.wardaxis.test")
        let decider = try decider(policy([auditing, enforcing]))
        
        let watched = try decider.decide(query(["watched", "wardaxis", "test"]), application: .unknown)
        let blocked = try decider.decide(query(["blocked", "wardaxis", "test"]), application: .unknown)
        let drain = decider.auditBuffer.drain()
        
        #expect(watched.isForward)
        #expect(watched.policyVerdict.decision.ruleIdentifier == "watch")
        #expect(blocked.isBlock)
        #expect(drain.verdicts == [watched.policyVerdict])
    }
    
    @Test
    func `A buffer handed to the decider receives its audit verdicts`() throws {
        let buffer = AuditVerdictBuffer(capacity: 4)
        let decider = DNSQueryDecider(auditBuffer: buffer)
        try decider.store.publish(policy([denyHost("blocked.wardaxis.test")], mode: .audit))
        
        _ = try decider.decide(query(["blocked", "wardaxis", "test"]), application: .unknown)
        
        #expect(decider.auditBuffer === buffer)
        #expect(buffer.drain().verdicts.count == 1)
    }
    
    // MARK: - No policy
    
    @Test
    func `A decider with no published policy blocks every query`() throws {
        let decider = DNSQueryDecider()
        
        let verdict = try decider.decide(query(["example", "com"]), application: .unknown)
        
        #expect(verdict.isBlock)
        #expect(verdict.policyVerdict.policyIdentifier == nil)
    }
}
