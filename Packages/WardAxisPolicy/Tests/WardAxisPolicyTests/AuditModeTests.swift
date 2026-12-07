//
//  AuditModeTests.swift
//
//  Created on 28.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisCore
import WardAxisCoreSynthetic
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private let exampleHost = PolicyMatch(destinationHosts: ["www.example.test"])
private let exampleDomain = PolicyMatch(destinationHosts: ["*.example.test"])

private let exampleFlow = PolicyFlow.fixture(host: "www.example.test", address: "192.0.2.10", transport: .tcp, port: 443)

private func policy(
    _ mode: PolicyMode,
    revision: Int64 = 1,
    defaultAction: PolicyAction = .allow,
    rules: [PolicyRule] = [.fixture(.deny, match: exampleHost, identifier: "block")]
) -> SecurityPolicy {
    SecurityPolicy(identifier: "p1", revision: revision, mode: mode, defaultAction: defaultAction, rules: rules)
}

/// Collects what the store reports, as a provider's bounded buffer would.
private final class Reports: Sendable {
    private let verdicts = Mutex<[PolicyVerdict]>([])
    
    var all: [PolicyVerdict] {
        verdicts.withLock { $0 }
    }
    
    func record(_ verdict: PolicyVerdict) {
        verdicts.withLock { $0.append(verdict) }
    }
}

@Suite("Audit-only mode")
struct AuditModeTests {
    // MARK: - Audit policy
    
    @Test
    func `In audit mode a matching deny rule allows the flow and records the deny`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.audit)).decide(exampleFlow)
        #expect(verdict.appliedAction == .allow)
        #expect(verdict.decision == PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "block"))
        #expect(verdict.mode == .audit)
        #expect(verdict.isAuditOnly)
    }
    
    @Test
    func `In audit mode a deny by the default action is recorded with no rule`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.audit, defaultAction: .deny, rules: [])).decide(exampleFlow)
        #expect(verdict.appliedAction == .allow)
        #expect(verdict.decision == PolicyDecision(action: .deny, reason: .defaultAction, ruleIdentifier: nil))
        #expect(verdict.isAuditOnly)
    }
    
    @Test
    func `In audit mode an allow decision is not audit-only`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.audit, rules: [.fixture(.allow, match: exampleHost)])).decide(exampleFlow)
        #expect(verdict.appliedAction == .allow)
        #expect(!verdict.isAuditOnly)
    }
    
    @Test(arguments: [PolicyAction.allow, .deny])
    func `In enforce mode the decision is applied as is`(action: PolicyAction) throws {
        let verdict = try PolicySnapshotStore.published(policy(.enforce, rules: [.fixture(action, match: exampleHost)])).decide(exampleFlow)
        #expect(verdict.appliedAction == action)
        #expect(verdict.decision == verdict.enforcedDecision)
        #expect(!verdict.isAuditOnly)
    }
    
    @Test
    func `The audit fixture records the decisions the same policy enforces`() throws {
        let audit = try SchemaCodec.decode(SecurityPolicy.self, from: Fixture.data("policy-audit.v1"))
        let enforce = SecurityPolicy(
            identifier: audit.identifier,
            revision: audit.revision,
            mode: .enforce,
            defaultAction: audit.defaultAction,
            rules: audit.rules
        )
        let auditSnapshot = try PolicySnapshot(compiling: audit)
        let enforceSnapshot = try PolicySnapshot(compiling: enforce)
        let flows = [
            PolicyFlow.fixture(host: "tracker.example.net", transport: .tcp, port: 443),
            PolicyFlow.fixture(host: "www.example.org", transport: .udp, port: 443),
            exampleFlow,
            PolicyFlow()
        ]
        for flow in flows {
            let recorded = auditSnapshot.decide(flow)
            let enforced = enforceSnapshot.decide(flow)
            #expect(recorded.decision == enforced.decision)
            #expect(recorded.appliedAction == .allow)
            #expect(recorded.isAuditOnly == (enforced.appliedAction == .deny))
        }
    }
    
    @Test
    func `In audit mode an unknown field still records the fail-closed deny`() throws {
        let rule = PolicyRule.fixture(.deny, match: PolicyMatch(destinationHosts: ["www.example.test"], transport: .tcp))
        let verdict = try PolicySnapshotStore.published(policy(.audit, rules: [rule])).decide(PolicyFlow())
        #expect(verdict.decision == PolicyDecision(action: .deny, reason: .ruleUnknownField, ruleIdentifier: "r1"))
        #expect(verdict.appliedAction == .allow)
    }
    
    // MARK: - Audit rules
    
    @Test
    func `An audit deny rule records the deny and enforcement falls to the next rule`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.enforce, defaultAction: .allow, rules: [
            .fixture(.deny, match: exampleHost, audit: true, identifier: "trial", priority: 500),
            .fixture(.allow, match: exampleDomain, identifier: "web", priority: 100)
        ])).decide(exampleFlow)
        #expect(verdict.decision == PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "trial"))
        #expect(verdict.enforcedDecision == PolicyDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "web"))
        #expect(verdict.appliedAction == .allow)
        #expect(verdict.isAuditOnly)
    }
    
    @Test
    func `An audit allow rule never opens a flow that enforcement denies`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.enforce, defaultAction: .deny, rules: [
            .fixture(.allow, match: exampleHost, audit: true, identifier: "trial", priority: 10_000)
        ])).decide(exampleFlow)
        #expect(verdict.decision == PolicyDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "trial"))
        #expect(verdict.enforcedDecision == PolicyDecision(action: .deny, reason: .defaultAction, ruleIdentifier: nil))
        #expect(verdict.appliedAction == .deny)
        #expect(verdict.isAuditOnly)
    }
    
    @Test
    func `An audit rule that loses keeps the enforced decision as the record`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.enforce, rules: [
            .fixture(.allow, match: exampleHost, audit: true, identifier: "trial", priority: 10),
            .fixture(.deny, match: exampleHost, identifier: "block", priority: 900)
        ])).decide(exampleFlow)
        #expect(verdict.decision == PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "block"))
        #expect(verdict.decision == verdict.enforcedDecision)
        #expect(!verdict.isAuditOnly)
    }
    
    @Test
    func `An audit rule with the enforced action is not audit-only`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.enforce, rules: [
            .fixture(.deny, match: exampleHost, audit: true, identifier: "trial", priority: 500),
            .fixture(.deny, match: exampleDomain, identifier: "block", priority: 100)
        ])).decide(exampleFlow)
        #expect(verdict.decision.ruleIdentifier == "trial")
        #expect(verdict.enforcedDecision.ruleIdentifier == "block")
        #expect(!verdict.isAuditOnly)
    }
    
    @Test
    func `A disabled audit rule records nothing`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.enforce, rules: [
            .fixture(.deny, match: exampleHost, enabled: false, audit: true, identifier: "trial")
        ])).decide(exampleFlow)
        #expect(verdict.decision == PolicyDecision(action: .allow, reason: .defaultAction, ruleIdentifier: nil))
        #expect(!verdict.isAuditOnly)
    }
    
    @Test
    func `An audit rule is validated like an enforced one`() {
        #expect(throws: SchemaError.self) {
            try PolicySnapshot(compiling: policy(.enforce, rules: [.fixture(.deny, match: PolicyMatch(), audit: true)]))
        }
    }
    
    @Test
    func `The audit rule fixture records the trial deny and enforces the tracker block`() throws {
        let decoded = try SchemaCodec.decode(SecurityPolicy.self, from: Fixture.data("policy-audit-rule.v1"))
        let store = try PolicySnapshotStore.published(decoded)
        let cdn = store.decide(PolicyFlow.fixture(host: "img.cdn.example.net"))
        #expect(cdn.decision == PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "trial-block-cdn"))
        #expect(cdn.appliedAction == .allow)
        let tracker = store.decide(PolicyFlow.fixture(host: "tracker.example.net"))
        #expect(tracker.appliedAction == .deny)
        #expect(!tracker.isAuditOnly)
    }
    
    // MARK: - Reporting
    
    @Test
    func `The store reports every audit-only verdict and nothing else`() throws {
        let reports = Reports()
        let store = try PolicySnapshotStore.published(policy(.enforce, defaultAction: .deny, rules: [
            .fixture(.allow, match: exampleHost, audit: true, identifier: "trial-allow", priority: 500),
            .fixture(.deny, match: PolicyMatch(destinationHosts: ["tracker.example.test"]), identifier: "block")
        ]), onAuditOnly: reports.record)
        let trial = store.decide(exampleFlow)
        _ = store.decide(PolicyFlow.fixture(host: "tracker.example.test"))
        _ = store.decide(PolicyFlow.fixture(host: "other.example.test"))
        #expect(reports.all == [trial])
    }
    
    @Test
    func `An audit policy reports each deny it lets through`() throws {
        let reports = Reports()
        let store = try PolicySnapshotStore.published(policy(.audit), onAuditOnly: reports.record)
        let verdict = store.decide(exampleFlow)
        _ = store.decide(PolicyFlow.fixture(host: "other.example.test"))
        #expect(reports.all == [verdict])
        #expect(reports.all.first?.decision.ruleIdentifier == "block")
    }
    
    @Test
    func `A decision on a held snapshot still reports its audit-only verdict`() throws {
        let reports = Reports()
        let store = try PolicySnapshotStore.published(policy(.audit), onAuditOnly: reports.record)
        let held = try #require(store.current)
        
        let verdict = store.decide(exampleFlow, on: held)
        
        #expect(reports.all == [verdict])
    }
    
    @Test
    func `The report runs outside the lock, so it can read the store`() throws {
        let reports = Reports()
        let box = Mutex<PolicySnapshotStore?>(nil)
        let store = try PolicySnapshotStore.published(policy(.audit)) { verdict in
            // A report under the lock would deadlock here.
            _ = box.withLock { $0 }?.current
            reports.record(verdict)
        }
        box.withLock { $0 = store }
        _ = store.decide(exampleFlow)
        #expect(reports.all.count == 1)
    }
    
    @Test
    func `With no snapshot nothing is reported`() {
        let reports = Reports()
        let store = PolicySnapshotStore(onAuditOnly: reports.record)
        #expect(store.decide(exampleFlow).appliedAction == .deny)
        #expect(reports.all.isEmpty)
    }
    
    @Test
    func `An audit policy reports a deny that an audit rule hides`() throws {
        let reports = Reports()
        let store = try PolicySnapshotStore.published(policy(.audit, defaultAction: .deny, rules: [
            .fixture(.allow, match: exampleHost, audit: true, identifier: "trial", priority: 10_000)
        ]), onAuditOnly: reports.record)
        let verdict = store.decide(exampleFlow)
        #expect(verdict.decision == PolicyDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "trial"))
        #expect(verdict.enforcedDecision == PolicyDecision(action: .deny, reason: .defaultAction, ruleIdentifier: nil))
        #expect(verdict.appliedAction == .allow)
        #expect(verdict.isAuditOnly)
        #expect(reports.all == [verdict])
    }
    
    @Test
    func `An audit policy reports an enforced deny below an audit deny rule`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.audit, rules: [
            .fixture(.deny, match: exampleHost, audit: true, identifier: "trial", priority: 500),
            .fixture(.deny, match: exampleDomain, identifier: "block", priority: 100)
        ])).decide(exampleFlow)
        #expect(verdict.enforcedDecision.ruleIdentifier == "block")
        #expect(verdict.isAuditOnly)
    }
    
    @Test
    func `A verdict names the policy and revision that decided it`() throws {
        let verdict = try PolicySnapshotStore.published(policy(.audit, revision: 4)).decide(exampleFlow)
        #expect(verdict.policyIdentifier == "p1")
        #expect(verdict.revision == 4)
    }
    
    @Test
    func `A report keeps its revision when a newer policy is published before it is read`() throws {
        let reports = Reports()
        let box = Mutex<PolicySnapshotStore?>(nil)
        let store = try PolicySnapshotStore.published(policy(.audit, revision: 1)) { verdict in
            // A publish between the decision and the report must not change what the report names.
            _ = try? box.withLock { $0 }?.publish(policy(.audit, revision: 2, rules: [.fixture(.allow, match: exampleHost, identifier: "block")]))
            reports.record(verdict)
        }
        box.withLock { $0 = store }
        _ = store.decide(exampleFlow)
        #expect(store.current?.revision == 2)
        #expect(reports.all.map(\.revision) == [1])
        #expect(reports.all.first?.decision == PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "block"))
    }
    
    // MARK: - Abuse paths
    
    @Test
    func `With no snapshot the store enforces a deny and never audits`() {
        let verdict = PolicySnapshotStore().decide(exampleFlow)
        #expect(verdict.mode == .enforce)
        #expect(verdict.appliedAction == .deny)
        #expect(!verdict.isAuditOnly)
        // Tells a no-policy deny apart from a deny by `defaultAction`.
        #expect(verdict.policyIdentifier == nil)
        #expect(verdict.revision == nil)
    }
    
    @Test
    func `A replayed older audit policy cannot switch enforcement off`() throws {
        let store = try PolicySnapshotStore.published(policy(.audit, revision: 3))
        try store.publish(policy(.enforce, revision: 4))
        #expect(throws: PolicyPublishError.stale(activeRevision: 4, offeredRevision: 3)) {
            try store.publish(policy(.audit, revision: 3))
        }
        #expect(store.decide(exampleFlow).appliedAction == .deny)
    }
    
    @Test
    func `An invalid audit policy update keeps enforcement on`() throws {
        let store = try PolicySnapshotStore.published(policy(.enforce))
        let invalid = policy(.audit, revision: 2, rules: [.fixture(.deny, match: exampleHost, priority: 10_001)])
        #expect(throws: PolicyPublishError.self) {
            try store.publish(invalid)
        }
        #expect(store.decide(exampleFlow).appliedAction == .deny)
        #expect(store.decide(exampleFlow).mode == .enforce)
    }
    
    @Test(arguments: ["policy-unknown-mode", "policy-missing-mode", "policy-missing-audit", "policy-audit-as-string"])
    func `A source update with an unknown or missing mode or audit flag keeps enforcement on`(fixture: String) async throws {
        let store = try PolicySnapshotStore.published(policy(.enforce))
        let source = try FixturePolicySource(data: Fixture.data(fixture))
        await #expect(throws: PolicyPublishError.self) {
            try await store.publish(from: source)
        }
        #expect(store.decide(exampleFlow).appliedAction == .deny)
    }
    
    @Test
    func `A newer policy switches between audit and enforce`() throws {
        let store = try PolicySnapshotStore.published(policy(.audit, revision: 1))
        #expect(store.decide(exampleFlow).appliedAction == .allow)
        try store.publish(policy(.enforce, revision: 2))
        #expect(store.decide(exampleFlow).appliedAction == .deny)
        try store.publish(policy(.audit, revision: 3))
        #expect(store.decide(exampleFlow).appliedAction == .allow)
    }
}
