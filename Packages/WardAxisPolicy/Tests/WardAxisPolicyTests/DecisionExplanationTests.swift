//
//  DecisionExplanationTests.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private let trackerHost = "tracker.example.test"
private let trackerAddress = "192.0.2.66"

private let trackerFlow = PolicyFlow.fixture(host: trackerHost, address: trackerAddress, transport: .tcp, port: 443)

private let blockTracker = PolicyRule.fixture(.deny, match: PolicyMatch(destinationHosts: [trackerHost]), identifier: "block-tracker")

private func store(
    mode: PolicyMode = .enforce,
    revision: Int64 = 7,
    defaultAction: PolicyAction = .allow,
    rules: [PolicyRule] = [blockTracker]
) throws -> PolicySnapshotStore {
    try PolicySnapshotStore.published(SecurityPolicy(identifier: "corp-policy", revision: revision, mode: mode, defaultAction: defaultAction, rules: rules))
}

/// The event a provider builds from a verdict, written and read back through the codec.
private func readBack(_ verdict: PolicyVerdict, host: String = trackerHost) throws -> FlowSummary? {
    let event = SecurityEvent(
        identifier: UUID(),
        occurredAt: Date(timeIntervalSince1970: 1_796_000_000),
        provenance: .live,
        kind: .flowDecision,
        application: nil,
        flow: verdict.flowSummary(remoteHost: host, remotePort: 443, transport: .tcp),
        policy: nil
    )
    return try SchemaCodec.decode(SecurityEvent.self, from: SchemaCodec.encode(event)).flow
}

@Suite("Decision explanations")
struct DecisionExplanationTests {
    // MARK: - Acceptance
    
    @Test
    func `Given a denied flow, when its event is read, then the matched rule and reason are present`() throws {
        let flow = try #require(try readBack(store().decide(trackerFlow)))
        #expect(flow.action == .deny)
        #expect(flow.decision.ruleIdentifier == "block-tracker")
        #expect(flow.decision.reason == .ruleMatched)
        #expect(flow.decision.policy == PolicyReference(identifier: "corp-policy", revision: 7))
        #expect(flow.decision.audit == false)
    }
    
    // MARK: - Reasons
    
    @Test
    func `A deny applied because a field was unknown says so`() throws {
        let verdict = try store().decide(PolicyFlow())
        #expect(verdict.decision.reason == .ruleUnknownField)
        let flow = try #require(try readBack(verdict))
        #expect(flow.decision.reason == .ruleUnknownField)
        #expect(flow.decision.ruleIdentifier == "block-tracker")
    }
    
    @Test
    func `The default action names the policy and no rule`() throws {
        let flow = try #require(try readBack(store(defaultAction: .deny).decide(PolicyFlow.fixture(host: "www.example.test")), host: "www.example.test"))
        #expect(flow.decision == DecisionExplanation(
            action: .deny,
            reason: .defaultAction,
            ruleIdentifier: nil,
            policy: PolicyReference(identifier: "corp-policy", revision: 7),
            mode: .enforce,
            audit: false
        ))
    }
    
    @Test
    func `No active policy denies and names neither a rule nor a policy`() throws {
        let verdict = PolicySnapshotStore().decide(trackerFlow)
        #expect(verdict.decision == .noActivePolicy)
        let flow = try #require(try readBack(verdict))
        #expect(flow.action == .deny)
        #expect(flow.decision == DecisionExplanation(action: .deny, reason: .noActivePolicy, ruleIdentifier: nil, policy: nil, mode: .enforce, audit: false))
    }
    
    @Test
    func `A verdict keeps its own policy revision after a newer publish`() throws {
        let store = try store()
        let verdict = store.decide(trackerFlow)
        try store.publish(SecurityPolicy(identifier: "corp-policy", revision: 8, mode: .enforce, defaultAction: .allow, rules: []))
        #expect(verdict.explanation.policy?.revision == 7)
        #expect(store.decide(trackerFlow).explanation.policy?.revision == 8)
    }
    
    // MARK: - Audit
    
    @Test
    func `An audit policy records the deny it let through`() throws {
        let flow = try #require(try readBack(store(mode: .audit).decide(trackerFlow)))
        #expect(flow.action == .allow)
        #expect(flow.decision.action == .deny)
        #expect(flow.decision.ruleIdentifier == "block-tracker")
        #expect(flow.decision.mode == .audit)
        #expect(flow.decision.audit)
    }
    
    @Test
    func `An audit rule records its deny while the enforced rule applies`() throws {
        let trial = PolicyRule.fixture(.deny, match: PolicyMatch(destinationHosts: ["*.example.test"]), audit: true, identifier: "trial", priority: 500)
        let allow = PolicyRule.fixture(.allow, match: PolicyMatch(destinationHosts: [trackerHost]), identifier: "allow-tracker")
        let flow = try #require(try readBack(store(rules: [trial, allow]).decide(trackerFlow)))
        #expect(flow.action == .allow)
        #expect(flow.decision.action == .deny)
        #expect(flow.decision.ruleIdentifier == "trial")
        #expect(flow.decision.audit)
        #expect(flow.decision.enforced == EnforcedDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "allow-tracker"))
    }
    
    @Test
    func `In an audit policy, a trial allow over the default deny still names the default`() throws {
        let trial = PolicyRule.fixture(.allow, match: PolicyMatch(destinationHosts: [trackerHost]), audit: true, identifier: "trial")
        let flow = try #require(try readBack(store(mode: .audit, defaultAction: .deny, rules: [trial]).decide(trackerFlow)))
        #expect(flow.action == .allow)
        #expect(flow.decision.action == .allow)
        #expect(flow.decision.audit)
        #expect(flow.decision.enforced == EnforcedDecision(action: .deny, reason: .defaultAction, ruleIdentifier: nil))
    }
    
    @Test
    func `An audit rule that agrees with the enforced action still names the enforced rule`() throws {
        let trial = PolicyRule.fixture(.allow, match: PolicyMatch(destinationHosts: ["*.example.test"]), audit: true, identifier: "trial", priority: 500)
        let allow = PolicyRule.fixture(.allow, match: PolicyMatch(destinationHosts: [trackerHost]), identifier: "allow-tracker")
        let flow = try #require(try readBack(store(rules: [trial, allow]).decide(trackerFlow)))
        #expect(flow.decision.audit == false)
        #expect(flow.decision.ruleIdentifier == "trial")
        #expect(flow.decision.enforced == EnforcedDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "allow-tracker"))
    }
    
    @Test
    func `Without an audit rule the event carries no enforced part`() throws {
        let flow = try #require(try readBack(store().decide(trackerFlow)))
        #expect(flow.decision.enforced == nil)
    }
    
    // MARK: - Logs
    
    @Test
    func `The log description names the rule, policy and reason`() throws {
        let description = try store().decide(trackerFlow).logDescription
        #expect(description == "applied=deny decision=deny reason=ruleMatched rule=block-tracker policy=corp-policy revision=7 mode=enforce audit=false")
    }
    
    @Test(arguments: [trackerFlow, PolicyFlow()])
    func `The log description never carries a flow field`(flow: PolicyFlow) throws {
        for verdict in try [store().decide(flow), store(mode: .audit).decide(flow), PolicySnapshotStore().decide(flow)] {
            let description = verdict.logDescription
            #expect(!description.contains(trackerHost))
            #expect(!description.contains(trackerAddress))
            #expect(!description.contains("443"))
        }
    }
}
