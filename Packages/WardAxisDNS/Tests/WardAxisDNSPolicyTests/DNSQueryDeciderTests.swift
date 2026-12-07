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
    revision: Int64 = 2,
    dnsResolvers: [DNSResolverEndpoint]? = nil
) -> SecurityPolicy {
    SecurityPolicy(identifier: "dns-test", revision: revision, mode: mode, defaultAction: defaultAction, rules: rules, dnsResolvers: dnsResolvers)
}

func decider(_ policy: SecurityPolicy) throws -> DNSQueryDecider {
    let decider = DNSQueryDecider()
    try decider.store.publish(policy)
    return decider
}

func denyHost(_ pattern: String, identifier: String = "deny-host") -> PolicyRule {
    rule(.deny, match: PolicyMatch(destinationHosts: [pattern]), identifier: identifier)
}

/// A response to a query for `labels` that follows `cnames` hop by hop and ends in `addresses`
/// A records, as a resolver sends it. Every name is written out, so the bytes are easy to read.
func answerWire(_ labels: [String], cnames: [[String]], addresses: Int = 0) -> [UInt8] {
    func name(_ labels: [String]) -> [UInt8] {
        labels.flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0]
    }
    func record(_ owner: [String], type: UInt8, rdata: [UInt8]) -> [UInt8] {
        name(owner) + [0, type, 0, 1, 0, 0, 0, 60, UInt8(rdata.count >> 8), UInt8(rdata.count & 0xFF)] + rdata
    }
    let count = UInt16(cnames.count + addresses)
    var wire: [UInt8] = [0x12, 0x34, 0x81, 0x80, 0, 1, UInt8(count >> 8), UInt8(count & 0xFF), 0, 0, 0, 0]
    wire += name(labels) + [0, 1, 0, 1]
    var owner = labels
    for target in cnames {
        wire += record(owner, type: 5, rdata: name(target))
        owner = target
    }
    for _ in 0..<addresses {
        wire += record(owner, type: 1, rdata: [192, 0, 2, 1])
    }
    return wire
}

func answerMessage(_ labels: [String], cnames: [[String]], addresses: Int = 0) throws -> DNSMessage {
    try DNSMessage(wire: answerWire(labels, cnames: cnames, addresses: addresses))
}

extension DNSAnswerVerdict {
    var blockedVerdict: PolicyVerdict? {
        if case .block(.policy(let verdict)) = self {
            return verdict
        }
        return nil
    }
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
    
    // MARK: - Aliases (ADR 0035 D5, C6)
    
    @Test
    func `An allowed name whose answer is a CNAME to a denied name is blocked`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        let answer = try answerMessage(["allowed", "example"], cnames: [["blocked", "wardaxis", "test"]], addresses: 1)
        
        #expect(try decider.decide(query(["allowed", "example"]), application: .unknown).isForward)
        let blocked = try #require(decider.decide(answer: answer, application: .unknown).blockedVerdict)
        
        #expect(blocked.decision.ruleIdentifier == "deny-host")
        #expect(blocked.appliedAction == .deny)
    }
    
    @Test(arguments: [["BLOCKED", "WardAxis", "TEST"], ["blocked", "wardaxis", "test"], ["bLoCkEd", "WARDAXIS", "test"]])
    func `A CNAME target that differs only by case from a denied name is blocked`(target: [String]) throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        
        #expect(try decider.decide(answer: answerMessage(["allowed", "example"], cnames: [target]), application: .unknown).blockedVerdict != nil)
    }
    
    @Test
    func `A chain of allowed aliases is forwarded`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        let chain = [["www", "example", "com"], ["edge", "cdn", "test"], ["node", "cdn", "test"]]
        
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: chain, addresses: 2), application: .unknown) == .forward)
    }
    
    @Test
    func `A denied name in the middle of a chain blocks the whole answer`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        let chain = [["www", "example", "com"], ["blocked", "wardaxis", "test"], ["node", "cdn", "test"]]
        
        let verdict = try decider.decide(answer: answerMessage(["app", "example"], cnames: chain, addresses: 1), application: .unknown)
        
        #expect(verdict.blockedVerdict?.decision.ruleIdentifier == "deny-host")
    }
    
    @Test
    func `The first denied alias decides, not a later one`() throws {
        let rules = [denyHost("first.wardaxis.test", identifier: "deny-first"), denyHost("second.wardaxis.test", identifier: "deny-second")]
        let decider = try decider(policy(rules))
        let chain = [["ok", "example"], ["first", "wardaxis", "test"], ["second", "wardaxis", "test"]]
        
        let verdict = try decider.decide(answer: answerMessage(["app", "example"], cnames: chain), application: .unknown)
        
        #expect(verdict.blockedVerdict?.decision.ruleIdentifier == "deny-first")
    }
    
    @Test
    func `A wildcard rule on the target blocks every name below the apex but not the apex`() throws {
        let decider = try decider(policy([denyHost("*.tracker.test")]))
        
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: [["cdn", "tracker", "test"]]), application: .unknown).blockedVerdict != nil)
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: [["a", "b", "tracker", "test"]]), application: .unknown).blockedVerdict != nil)
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: [["tracker", "test"]]), application: .unknown) == .forward)
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: [["cdn", "xtracker", "test"]]), application: .unknown) == .forward)
    }
    
    @Test
    func `An answer without a CNAME decides no name, so even a deny-by-default policy forwards it`() throws {
        let decider = try decider(policy([], defaultAction: .deny))
        
        #expect(try decider.decide(query(["example", "com"]), application: .unknown).isBlock)
        #expect(try decider.decide(answer: answerMessage(["example", "com"], cnames: [], addresses: 3), application: .unknown) == .forward)
        #expect(try decider.decide(answer: answerMessage(["example", "com"], cnames: []), application: .unknown) == .forward)
    }
    
    @Test
    func `A decider with no published policy blocks an answer that holds an alias`() throws {
        let decider = DNSQueryDecider()
        
        #expect(try decider.decide(answer: answerMessage(["example", "com"], cnames: [["edge", "example", "com"]]), application: .unknown).blockedVerdict != nil)
    }
    
    @Test
    func `An answer with 16 CNAME records is forwarded and one with 17 is blocked`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        let targets = (0..<17).map { ["hop\($0)", "example"] }
        
        #expect(DNSProxyLimits.maximumAliases == 16)
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: Array(targets.prefix(16)), addresses: 1), application: .unknown) == .forward)
        
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: targets), application: .unknown) == .block(.aliasLimit))
    }
    
    @Test
    func `Only CNAME records count toward the alias limit`() throws {
        let decider = try decider(policy([]))
        let targets = (0..<16).map { ["hop\($0)", "example"] }
        
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: targets, addresses: 40), application: .unknown) == .forward)
    }
    
    @Test
    func `Under an audit policy 17 CNAME records still block and record nothing`() throws {
        let decider = try decider(policy([denyHost("*.watched.test")], mode: .audit))
        let targets = (0..<17).map { ["hop\($0)", "watched", "test"] }
        
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: targets), application: .unknown) == .block(.aliasLimit))
        #expect(decider.auditBuffer.drain().verdicts.isEmpty)
        
        #expect(try decider.decide(answer: answerMessage(["app", "example"], cnames: Array(targets.prefix(16))), application: .unknown) == .forward)
        #expect(decider.auditBuffer.drain().verdicts.count == 16)
    }
    
    @Test
    func `The alias limit leaves no audit record, because it is not a rule decision`() throws {
        let decider = try decider(policy([denyHost("blocked.wardaxis.test")]))
        let targets = (0..<17).map { ["hop\($0)", "example"] }
        
        _ = try decider.decide(answer: answerMessage(["app", "example"], cnames: targets), application: .unknown)
        
        #expect(decider.auditBuffer.drain().verdicts.isEmpty)
    }
    
    @Test
    func `Under an app rule, an unknown application blocks the alias and a known one is decided on its own identity`() throws {
        let denyCurl = rule(.deny, match: PolicyMatch(application: curlMatcher), identifier: "deny-curl")
        let decider = try decider(policy([denyCurl]))
        let answer = try answerMessage(["app", "example"], cnames: [["edge", "example", "com"]])
        
        let unknown = decider.decide(answer: answer, application: .unknown)
        
        #expect(unknown.blockedVerdict?.decision.ruleIdentifier == "deny-curl")
        #expect(decider.decide(answer: answer, application: curlApplication).blockedVerdict?.decision.ruleIdentifier == "deny-curl")
        #expect(decider.decide(answer: answer, application: safariApplication) == .forward)
    }
    
    @Test
    func `An allow rule for an application does not carry over to an unknown one at the alias`() throws {
        let allowCurl = rule(.allow, match: PolicyMatch(application: curlMatcher), identifier: "allow-curl")
        let decider = try decider(policy([allowCurl], defaultAction: .deny))
        let answer = try answerMessage(["app", "example"], cnames: [["edge", "example", "com"]])
        
        #expect(decider.decide(answer: answer, application: curlApplication) == .forward)
        #expect(decider.decide(answer: answer, application: .unknown).blockedVerdict != nil)
        #expect(decider.decide(answer: answer, application: safariApplication).blockedVerdict != nil)
    }
    
    // MARK: - Aliases in audit mode (ADR 0023, ADR 0035 D5)
    
    @Test
    func `An audit policy forwards the answer and records one verdict per alias, and none for the question`() throws {
        let decider = try decider(policy([denyHost("*.watched.test")], mode: .audit))
        let chain = [["a", "watched", "test"], ["b", "watched", "test"]]
        let answer = try answerMessage(["q", "watched", "test"], cnames: chain, addresses: 1)
        
        #expect(decider.decide(answer: answer, application: .unknown) == .forward)
        
        let drain = decider.auditBuffer.drain()
        #expect(drain.verdicts.count == 2)
        #expect(drain.verdicts.allSatisfy { $0.isAuditOnly })
        #expect(drain.dropped == 0)
    }
    
    @Test
    func `An answer to a denied question with no alias records nothing in audit mode`() throws {
        let decider = try decider(policy([denyHost("*.watched.test")], mode: .audit))
        
        #expect(try decider.decide(answer: answerMessage(["q", "watched", "test"], cnames: [], addresses: 1), application: .unknown) == .forward)
        
        #expect(decider.auditBuffer.drain().verdicts.isEmpty)
    }
    
    @Test
    func `The question and its alias are each recorded once when both are decided`() throws {
        let decider = try decider(policy([denyHost("*.watched.test")], mode: .audit))
        let question = try query(["q", "watched", "test"])
        let answer = try answerMessage(["q", "watched", "test"], cnames: [["a", "watched", "test"]])
        
        #expect(decider.decide(question, application: .unknown).isForward)
        #expect(decider.decide(answer: answer, application: .unknown) == .forward)
        
        #expect(decider.auditBuffer.drain().verdicts.count == 2)
    }
    
    @Test
    func `An audit rule on an alias forwards and records while an enforced rule on another blocks`() throws {
        let auditing = rule(.deny, match: PolicyMatch(destinationHosts: ["watched.wardaxis.test"]), identifier: "watch", audit: true)
        let decider = try decider(policy([auditing, denyHost("blocked.wardaxis.test")]))
        
        let watched = try answerMessage(["app", "example"], cnames: [["watched", "wardaxis", "test"]])
        let blocked = try answerMessage(["app", "example"], cnames: [["blocked", "wardaxis", "test"]])
        
        #expect(decider.decide(answer: watched, application: .unknown) == .forward)
        #expect(decider.decide(answer: blocked, application: .unknown).blockedVerdict?.decision.ruleIdentifier == "deny-host")
        #expect(decider.auditBuffer.drain().verdicts.map(\.decision.ruleIdentifier) == ["watch"])
    }
    
    // MARK: - decide(name:)
    
    private static let namesDecided: [[String]] = [
        ["blocked", "wardaxis", "test"],
        ["BLOCKED", "WardAxis", "TEST"],
        ["example", "com"],
        ["a.b", "example"],
        ["ünïcode", "example"],
        ["_x", "blocked", "wardaxis", "test"],
        ["1", "2", "3", "4"],
        ["ads", "example"]
    ]
    
    @Test(arguments: namesDecided)
    func `Deciding a name gives the verdict of deciding a query for it, for every application`(labels: [String]) throws {
        let denyCurlHost = rule(.deny, match: PolicyMatch(application: curlMatcher, destinationHosts: ["example.com"]), identifier: "deny-curl-example")
        let decider = try decider(policy([denyHost("blocked.wardaxis.test"), denyHost("ads.example", identifier: "deny-ads"), denyCurlHost, denyHost("*.blocked.wardaxis.test", identifier: "deny-wild")]))
        let question = try query(labels)
        let name = try #require(question.question?.name)
        
        for application in [FlowApplication.unknown, curlApplication, safariApplication] {
            #expect(decider.decide(name: name, application: application) == decider.decide(question, application: application))
        }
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
