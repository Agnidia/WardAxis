//
//  RuleResolutionTests.swift
//
//  Created on 28.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisCoreSynthetic
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private let browser = ApplicationMatcher(signingIdentifier: "com.example.browser", teamIdentifier: "EXAMPLE001", isPlatformBinary: false)

private let browserFlow = FlowApplication(
    signingIdentifier: .known("com.example.browser"),
    team: .known(.team("EXAMPLE001")),
    bundleIdentifier: .known("com.example.browser")
)

private func flow(
    application: FlowApplication = browserFlow,
    host: String? = "www.example.test",
    address: String? = "192.0.2.10",
    transport: TransportProtocol? = .tcp,
    port: UInt16? = 443
) -> PolicyFlow {
    PolicyFlow(
        application: application,
        host: .known(host.flatMap(FlowHost.init(normalizing:))),
        address: .known(address.flatMap(FlowAddress.init(reported:))),
        transport: .known(transport),
        port: .known(port.map(FlowPort.init))
    )
}

private func rule(
    _ identifier: String,
    _ action: PolicyAction,
    priority: Int = 100,
    enabled: Bool = true,
    audit: Bool = false,
    _ match: PolicyMatch
) -> PolicyRule {
    .fixture(action, match: match, enabled: enabled, audit: audit, identifier: identifier, priority: priority)
}

private func policy(_ rules: [PolicyRule], defaultAction: PolicyAction = .allow) -> SecurityPolicy {
    SecurityPolicy(identifier: "p1", revision: 1, mode: .enforce, defaultAction: defaultAction, rules: rules)
}

/// Resolves the rules in their given order and in reverse; both must agree.
private func resolve(_ rules: [PolicyRule], defaultAction: PolicyAction = .allow, _ flow: PolicyFlow = flow()) -> PolicyDecision {
    let forward = policy(rules, defaultAction: defaultAction).resolve(flow)
    #expect(policy(rules.reversed(), defaultAction: defaultAction).resolve(flow) == forward)
    return forward
}

private func decided(by identifier: String, _ action: PolicyAction, _ reason: DecisionReason = .ruleMatched) -> PolicyDecision {
    PolicyDecision(action: action, reason: reason, ruleIdentifier: identifier)
}

private let anyHost = PolicyMatch(destinationHosts: ["*.example.test"])

@Suite("Priority-based rule resolution")
struct RuleResolutionTests {
    // MARK: - Acceptance
    
    @Test(arguments: [PolicyAction.deny, .allow])
    func `The higher priority decides between two conflicting rules, every time`(winner: PolicyAction) {
        let loser: PolicyAction = winner == .deny ? .allow : .deny
        let rules = [rule("low", loser, priority: 10, anyHost), rule("high", winner, priority: 20, anyHost)]
        for _ in 0..<100 {
            #expect(resolve(rules) == decided(by: "high", winner))
        }
    }
    
    @Test
    func `Priority decides before specificity`() {
        let narrow = rule("narrow", .deny, priority: 10, PolicyMatch(application: browser, destinationHosts: ["www.example.test"], transport: .tcp))
        let broad = rule("broad", .allow, priority: 11, anyHost)
        #expect(resolve([narrow, broad]) == decided(by: "broad", .allow))
    }
    
    @Test
    func `The bounds of the priority range order like any other value`() {
        let rules = [rule("min", .deny, priority: 0, anyHost), rule("max", .allow, priority: 10_000, anyHost)]
        #expect(resolve(rules) == decided(by: "max", .allow))
    }
    
    // MARK: - Specificity
    
    @Test
    func `More named criteria are more specific`() {
        let rules = [rule("a", .deny, anyHost), rule("b", .allow, PolicyMatch(destinationHosts: ["*.example.test"], transport: .tcp))]
        #expect(resolve(rules) == decided(by: "b", .allow))
    }
    
    @Test
    func `A bundle identifier counts as one more criterion`() {
        let pinned = ApplicationMatcher(
            signingIdentifier: "com.example.browser",
            teamIdentifier: "EXAMPLE001",
            isPlatformBinary: false,
            bundleIdentifier: "com.example.browser"
        )
        let rules = [rule("a", .deny, PolicyMatch(application: browser)), rule("b", .allow, PolicyMatch(application: pinned))]
        #expect(resolve(rules) == decided(by: "b", .allow))
    }
    
    @Test
    func `An exact host is more specific than a wildcard`() {
        let rules = [rule("a", .deny, anyHost), rule("b", .allow, PolicyMatch(destinationHosts: ["www.example.test"]))]
        #expect(resolve(rules) == decided(by: "b", .allow))
    }
    
    @Test
    func `A wildcard with more labels is more specific`() {
        let deep = PolicyMatch(destinationHosts: ["*.eu.example.test"])
        let rules = [rule("a", .deny, anyHost), rule("b", .allow, deep)]
        #expect(resolve(rules, flow(host: "www.eu.example.test")) == decided(by: "b", .allow))
    }
    
    @Test
    func `The broadest host of a list decides its rank`() {
        let mixed = PolicyMatch(destinationHosts: ["www.example.test", "*.example.test"])
        let rules = [rule("a", .allow, mixed), rule("b", .deny, PolicyMatch(destinationHosts: ["www.example.test"]))]
        #expect(resolve(rules) == decided(by: "b", .deny))
    }
    
    @Test
    func `A longer prefix is more specific`() {
        let rules = [
            rule("a", .deny, PolicyMatch(destinationNetworks: ["192.0.0.0/16"])),
            rule("b", .allow, PolicyMatch(destinationNetworks: ["192.0.2.0/24"]))
        ]
        #expect(resolve(rules) == decided(by: "b", .allow))
    }
    
    @Test
    func `An IPv4 host network ranks with an IPv6 host network`() {
        let rules = [
            rule("a", .allow, PolicyMatch(destinationNetworks: ["192.0.2.10/32", "2001:db8::1/128"])),
            rule("b", .allow, PolicyMatch(destinationNetworks: ["192.0.2.10/32"]))
        ]
        // Equal specificity and action, so the lower identifier decides.
        #expect(resolve(rules) == decided(by: "a", .allow))
    }
    
    @Test
    func `The broadest network of a list decides its rank`() {
        let rules = [
            rule("a", .allow, PolicyMatch(destinationNetworks: ["192.0.2.10/32", "0.0.0.0/0"])),
            rule("b", .deny, PolicyMatch(destinationNetworks: ["192.0.2.0/24"]))
        ]
        #expect(resolve(rules) == decided(by: "b", .deny))
    }
    
    @Test
    func `Fewer covered ports are more specific`() {
        let rules = [
            rule("a", .deny, PolicyMatch(destinationPorts: [PortRange(first: 1, last: 1024)])),
            rule("b", .allow, PolicyMatch(destinationPorts: [PortRange(first: 443, last: 443), PortRange(first: 8000, last: 8099)]))
        ]
        #expect(resolve(rules) == decided(by: "b", .allow))
    }
    
    @Test
    func `Overlapping port ranges count each port once`() {
        let rules = [
            rule("r-deny", .deny, PolicyMatch(destinationPorts: [PortRange(first: 1, last: 100), PortRange(first: 50, last: 150)])),
            rule("r-allow", .allow, PolicyMatch(destinationPorts: [PortRange(first: 1, last: 200)]))
        ]
        #expect(resolve(rules, flow(port: 60)) == decided(by: "r-deny", .deny))
        let adjacent = rule("adjacent", .allow, PolicyMatch(destinationPorts: [PortRange(first: 1, last: 10), PortRange(first: 11, last: 20)]))
        let single = rule("single", .deny, PolicyMatch(destinationPorts: [PortRange(first: 1, last: 20)]))
        // 20 ports each: a full tie, so the deny decides.
        #expect(resolve([adjacent, single], flow(port: 5)) == decided(by: "single", .deny))
    }
    
    @Test
    func `A criterion that excludes nothing earns no specificity`() {
        let deny = rule("deny", .deny, PolicyMatch(destinationHosts: ["www.example.test"]))
        let everyPort = rule("allow", .allow, PolicyMatch(destinationHosts: ["*.example.test"], destinationPorts: [PortRange(first: 1, last: 65_535)]))
        #expect(resolve([deny, everyPort]) == decided(by: "deny", .deny))
        let everyAddress = rule("allow", .allow, PolicyMatch(destinationHosts: ["*.example.test"], destinationNetworks: ["0.0.0.0/0", "::/0"]))
        #expect(resolve([deny, everyAddress]) == decided(by: "deny", .deny))
        // One family only still narrows the match.
        let ipv4Only = rule("allow", .allow, PolicyMatch(destinationHosts: ["*.example.test"], destinationNetworks: ["0.0.0.0/0"]))
        #expect(resolve([deny, ipv4Only]) == decided(by: "allow", .allow))
    }
    
    @Test
    func `The criteria are ranked in the order application, host, network, ports`() {
        let hostRule = rule("a", .allow, PolicyMatch(destinationHosts: ["www.example.test"]))
        let networkRule = rule("b", .deny, PolicyMatch(destinationNetworks: ["192.0.2.10/32"]))
        let portRule = rule("c", .deny, PolicyMatch(destinationPorts: [PortRange(first: 443, last: 443)]))
        #expect(resolve([networkRule, hostRule, portRule]) == decided(by: "a", .allow))
        #expect(resolve([portRule, networkRule]) == decided(by: "b", .deny))
    }
    
    // MARK: - Ties
    
    @Test
    func `A deny wins over an allow of equal priority and specificity`() {
        let rules = [rule("a", .allow, anyHost), rule("z", .deny, anyHost)]
        #expect(resolve(rules) == decided(by: "z", .deny))
    }
    
    @Test
    func `The lower identifier in byte order decides between equal rules of one action`() {
        #expect(resolve([rule("r9", .deny, anyHost), rule("r10", .deny, anyHost)]) == decided(by: "r10", .deny))
        #expect(resolve([rule("b", .allow, anyHost), rule("B", .allow, anyHost)]) == decided(by: "B", .allow))
    }
    
    @Test
    func `Duplicate identifiers that bypassed validation resolve to the deny`() {
        let rules = [rule("dup", .allow, anyHost), rule("dup", .deny, anyHost)]
        #expect(resolve(rules) == decided(by: "dup", .deny))
    }
    
    // MARK: - Default action
    
    @Test(arguments: [PolicyAction.deny, .allow])
    func `The default action decides when no rule applies`(defaultAction: PolicyAction) {
        #expect(resolve([], defaultAction: defaultAction) == PolicyDecision(action: defaultAction, reason: .defaultAction, ruleIdentifier: nil))
        let other = rule("a", .deny, PolicyMatch(destinationHosts: ["other.example"]))
        #expect(resolve([other], defaultAction: defaultAction) == PolicyDecision(action: defaultAction, reason: .defaultAction, ruleIdentifier: nil))
    }
    
    @Test
    func `A disabled rule never decides, whatever its priority`() {
        let disabled = rule("off", .allow, priority: 10_000, enabled: false, anyHost)
        #expect(resolve([disabled], defaultAction: .deny) == PolicyDecision(action: .deny, reason: .defaultAction, ruleIdentifier: nil))
        #expect(resolve([disabled, rule("on", .deny, priority: 0, anyHost)]) == decided(by: "on", .deny))
    }
    
    // MARK: - Every criterion
    
    @Test
    func `A rule applies only when every criterion it names applies`() {
        let match = PolicyMatch(
            application: browser,
            destinationHosts: ["*.example.test"],
            destinationNetworks: ["192.0.2.0/24"],
            transport: .tcp,
            destinationPorts: [PortRange(first: 443, last: 443)]
        )
        let all = rule("all", .deny, match)
        #expect(all.applies(to: flow()))
        #expect(!all.applies(to: flow(application: FlowApplication(signingIdentifier: .known("other"), team: .known(.withoutTeam), bundleIdentifier: .known(nil)))))
        #expect(!all.applies(to: flow(host: "www.other.test")))
        #expect(!all.applies(to: flow(address: "198.51.100.1")))
        #expect(!all.applies(to: flow(transport: .udp)))
        #expect(!all.applies(to: flow(port: 80)))
    }
    
    // MARK: - Unknown fields
    
    @Test
    func `An allow with an unknown field falls through to the next rule`() {
        let unknownHost = PolicyFlow(application: browserFlow, host: .unknown, address: .known(nil), transport: .known(.tcp), port: .known(FlowPort(443)))
        let rules = [rule("allow", .allow, priority: 900, anyHost), rule("fallback", .deny, priority: 1, PolicyMatch(transport: .tcp))]
        #expect(resolve(rules, unknownHost) == decided(by: "fallback", .deny))
        #expect(resolve([rules[0]], defaultAction: .deny, unknownHost) == PolicyDecision(action: .deny, reason: .defaultAction, ruleIdentifier: nil))
    }
    
    @Test
    func `A deny with an unknown field applies and outranks a lower allow`() {
        let unknownApplication = flow(application: .unknown)
        let rules = [rule("deny", .deny, priority: 900, PolicyMatch(application: browser)), rule("allow", .allow, priority: 100, anyHost)]
        #expect(resolve(rules, unknownApplication) == decided(by: "deny", .deny, .ruleUnknownField))
    }
    
    @Test
    func `A known contradiction keeps a deny from applying despite an unknown field`() {
        let unknownHost = PolicyFlow(application: browserFlow, host: .unknown, transport: .known(.udp), port: .known(FlowPort(53)))
        let tcpOnly = rule("deny", .deny, PolicyMatch(destinationHosts: ["*.example.test"], transport: .tcp))
        #expect(resolve([tcpOnly], unknownHost) == PolicyDecision(action: .allow, reason: .defaultAction, ruleIdentifier: nil))
    }
    
    // MARK: - Bypassed validation
    
    @Test(arguments: [10_001, Int.max, -1, Int.min])
    func `An allow with a priority outside the range never applies`(priority: Int) {
        let rules = [rule("rogue", .allow, priority: priority, anyHost), rule("deny", .deny, priority: 0, PolicyMatch(transport: .tcp))]
        #expect(resolve(rules) == decided(by: "deny", .deny))
    }
    
    @Test
    func `A deny with a priority outside the range applies at the nearest bound`() {
        let high = rule("high", .deny, priority: Int.max, anyHost)
        let low = rule("low", .deny, priority: Int.min, anyHost)
        #expect(resolve([high, rule("max", .allow, priority: 10_000, anyHost)]) == decided(by: "high", .deny))
        #expect(resolve([low, rule("min", .allow, priority: 1, anyHost)]) == decided(by: "min", .allow))
        #expect(resolve([low], defaultAction: .allow) == decided(by: "low", .deny))
    }
    
    @Test
    func `Entries that bypassed validation rank as the broadest`() {
        let invalidHost = rule("a", .deny, PolicyMatch(destinationHosts: ["www.example.test", "*.test", "*"]))
        #expect(resolve([invalidHost, rule("b", .allow, anyHost)]) == decided(by: "b", .allow))
        
        let invalidNetwork = rule("a", .deny, PolicyMatch(destinationNetworks: ["192.0.2.10/32", "192.0.2.10/24"]))
        #expect(resolve([invalidNetwork, rule("b", .allow, PolicyMatch(destinationNetworks: ["::/0", "0.0.0.0/0"]))]) == decided(by: "a", .deny))
        #expect(resolve([invalidNetwork, rule("b", .allow, PolicyMatch(destinationNetworks: ["0.0.0.0/0"]))]) == decided(by: "b", .allow))
        
        let invalidPort = rule("a", .deny, PolicyMatch(destinationPorts: [PortRange(first: 443, last: 443), PortRange(first: 5, last: 1)]))
        #expect(resolve([invalidPort, rule("b", .allow, PolicyMatch(destinationPorts: [PortRange(first: 1, last: 65_534)]))]) == decided(by: "b", .allow))
    }
    
    @Test
    func `Empty lists that bypassed validation rank as an invalid entry does`() {
        #expect(PolicyMatch(destinationHosts: []).specificity == PolicyMatch(destinationHosts: ["*"]).specificity)
        #expect(PolicyMatch(destinationNetworks: []).specificity == PolicyMatch(destinationNetworks: ["192.0.2.10/24"]).specificity)
        #expect(PolicyMatch(destinationPorts: []).specificity == PolicyMatch(destinationPorts: [PortRange(first: 5, last: 1)]).specificity)
        #expect(PolicyMatch(destinationPorts: []).specificity < PolicyMatch(destinationPorts: [PortRange(first: 1, last: 65_534)]).specificity)
    }
    
    // MARK: - Bounds and fixtures
    
    @Test
    func `A policy at the rule limit resolves to its highest rule`() {
        let rules = (0..<PolicyLimits.maximumRuleCount).map { index in
            rule("r\(index)", index.isMultiple(of: 2) ? .deny : .allow, priority: index, anyHost)
        }
        let last = PolicyLimits.maximumRuleCount - 1
        #expect(resolve(rules) == decided(by: "r\(last)", last.isMultiple(of: 2) ? .deny : .allow))
    }
    
    @Test
    func `A policy over the rule limit that bypassed validation is denied`() {
        let rules = (0...PolicyLimits.maximumRuleCount).map { rule("r\($0)", .allow, anyHost) }
        #expect(resolve(rules) == PolicyDecision(action: .deny, reason: .noActivePolicy, ruleIdentifier: nil))
    }
    
    @Test
    func `The decoded fixture policy resolves by priority`() throws {
        let policy = try SchemaCodec.decode(SecurityPolicy.self, from: Fixture.data("policy.v1"))
        #expect(policy.resolve(flow(host: "www.example.org", port: 8080)) == decided(by: "browser-web", .allow))
        #expect(policy.resolve(flow(host: "tracker.example.net")) == decided(by: "block-tracker", .deny))
        #expect(policy.resolve(flow(host: "www.example.org", transport: .udp)) == PolicyDecision(action: .deny, reason: .defaultAction, ruleIdentifier: nil))
    }
    
    // MARK: - Properties
    
    static let seeds: [UInt64] = [1, 7, 42, 0xDEADBEEF]
    static let caseCount = 500
    
    @Test(arguments: seeds)
    func `Every engine verdict, enforce or audit, builds an event that validates`(seed: UInt64) throws {
        var random = SeededGenerator(seed: seed)
        for index in 0..<Self.caseCount {
            let rules = Self.randomRules(using: &random)
            let candidate = Self.randomFlow(using: &random)
            for mode in [PolicyMode.enforce, .audit] {
                for defaultAction in [PolicyAction.allow, .deny] {
                    let store = try PolicySnapshotStore.published(SecurityPolicy(identifier: "p1", revision: 1, mode: mode, defaultAction: defaultAction, rules: rules))
                    let verdict = store.decide(candidate)
                    let event = SecurityEvent(
                        identifier: UUID(),
                        occurredAt: Date(timeIntervalSince1970: 0),
                        provenance: .synthetic,
                        kind: .flowDecision,
                        application: nil,
                        flow: verdict.flowSummary(remoteHost: "www.example.org", remotePort: 443, transport: .tcp),
                        policy: nil
                    )
                    #expect(throws: Never.self, "seed \(seed), case \(index), \(mode), \(defaultAction)") { try event.validate() }
                    #expect((verdict.explanation.enforced == nil) == (verdict.enforcedDecision == verdict.decision))
                }
            }
        }
    }
    
    @Test(arguments: seeds)
    func `Every order of the rules gives the same decision`(seed: UInt64) {
        var random = SeededGenerator(seed: seed)
        for index in 0..<Self.caseCount {
            let rules = Self.randomRules(using: &random)
            let candidate = Self.randomFlow(using: &random)
            let expected = policy(rules).resolve(candidate)
            let shuffled = policy(rules.shuffled(using: &random)).resolve(candidate)
            #expect(shuffled == expected, "seed \(seed), case \(index)")
            // The snapshot stops at the first rule of its sorted order; it must agree with the full scan.
            #expect((try? PolicySnapshot(compiling: policy(rules)).resolve(candidate)) == expected, "seed \(seed), case \(index)")
            // Enforcement must decide as if the audit rules were absent (ADR 0023 D5).
            let enforced = policy(rules.filter { !$0.audit }).resolve(candidate)
            #expect((try? PolicySnapshot(compiling: policy(rules)).decide(candidate).enforcedDecision) == enforced, "seed \(seed), case \(index)")
            
            let applicable = rules.filter { $0.applies(to: candidate) }
            // A rule reason names a rule, and only a rule reason does (ADR 0024 D1).
            #expect(expected.reason.namesRule == (expected.ruleIdentifier != nil), "seed \(seed), case \(index)")
            guard let identifier = expected.ruleIdentifier else {
                #expect(applicable.isEmpty, "seed \(seed), case \(index)")
                continue
            }
            let winner = applicable.first { $0.identifier == identifier && $0.action == expected.action }
            #expect(winner != nil, "seed \(seed), case \(index)")
            #expect(winner?.application(to: candidate) == expected.reason, "seed \(seed), case \(index)")
            let topPriority = applicable.map(\.priority).max()
            #expect(winner?.priority == topPriority, "seed \(seed), case \(index)")
            // A rule of the same shape and priority is a full tie, so an allow may win only when no such deny exists.
            if expected.action == .allow, let winner {
                #expect(!applicable.contains { $0.action == .deny && $0.priority == winner.priority && $0.match == winner.match }, "seed \(seed), case \(index)")
            }
        }
    }
    
    private static let matchPool: [PolicyMatch] = [
        anyHost,
        PolicyMatch(destinationHosts: ["www.example.test"]),
        PolicyMatch(destinationNetworks: ["192.0.2.0/24"]),
        PolicyMatch(destinationNetworks: ["0.0.0.0/0", "::/0"]),
        PolicyMatch(transport: .tcp),
        PolicyMatch(destinationPorts: [PortRange(first: 443, last: 443)]),
        PolicyMatch(application: browser, destinationHosts: ["*.example.test"]),
        PolicyMatch(application: browser)
    ]
    
    private static func randomRules(using random: inout SeededGenerator) -> [PolicyRule] {
        (0..<(1 + random.next(below: 12))).map { index in
            rule(
                "r\(random.next(below: 6))-\(index)",
                random.nextBool() ? .deny : .allow,
                priority: [0, 10, 10, 20][random.next(below: 4)],
                enabled: random.next(below: 5) != 0,
                audit: random.next(below: 4) == 0,
                matchPool[random.next(below: matchPool.count)]
            )
        }
    }
    
    private static func randomFlow(using random: inout SeededGenerator) -> PolicyFlow {
        PolicyFlow(
            application: random.nextBool() ? browserFlow : .unknown,
            host: random.nextBool() ? .known(FlowHost(normalizing: "www.example.test")) : .unknown,
            address: .known(FlowAddress(reported: random.nextBool() ? "192.0.2.10" : "2001:db8::1")),
            transport: .known(random.nextBool() ? .tcp : .udp),
            port: .known(FlowPort(random.nextBool() ? 443 : 80))
        )
    }
}
