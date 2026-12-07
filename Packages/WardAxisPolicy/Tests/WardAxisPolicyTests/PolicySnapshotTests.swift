//
//  PolicySnapshotTests.swift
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

private let exampleHost = PolicyMatch(destinationHosts: ["www.example.test"])

private let exampleFlow = PolicyFlow.fixture(host: "www.example.test", address: "192.0.2.10", transport: .tcp, port: 443)

private func policy(
    revision: Int64,
    identifier: String = "p1",
    defaultAction: PolicyAction = .deny,
    rules: [PolicyRule] = [.fixture(.allow, match: exampleHost)]
) -> SecurityPolicy {
    SecurityPolicy(identifier: identifier, revision: revision, mode: .enforce, defaultAction: defaultAction, rules: rules)
}

private func publishedStore(revision: Int64 = 1) throws -> PolicySnapshotStore {
    try PolicySnapshotStore.published(policy(revision: revision))
}

@Suite("Compiled policy snapshots")
struct PolicySnapshotTests {
    // MARK: - Last-known-good
    
    @Test
    func `An invalid policy update keeps the previous snapshot active`() throws {
        let store = try publishedStore()
        let invalid = policy(revision: 2, rules: [.fixture(.deny, match: exampleHost, priority: 10_001)])
        #expect(throws: PolicyPublishError.self) {
            try store.publish(invalid)
        }
        #expect(store.current?.revision == 1)
        #expect(store.decide(exampleFlow).decision == PolicyDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "r1"))
    }
    
    @Test(arguments: [
        "policy-duplicate-rule",
        "policy-priority-too-high",
        "policy-empty-match",
        "policy-unknown-field",
        "policy-wrong-kind",
        "policy-missing-mode",
        "policy-duplicate-key"
    ])
    func `A refused source update keeps the previous snapshot active`(fixture: String) async throws {
        let store = try publishedStore()
        let source = try FixturePolicySource(data: Fixture.data(fixture))
        await #expect {
            try await store.publish(from: source)
        } throws: { error in
            guard case .invalid = error as? PolicyPublishError else {
                return false
            }
            return true
        }
        #expect(store.current?.revision == 1)
    }
    
    @Test
    func `A valid source update replaces the snapshot`() async throws {
        let store = try publishedStore()
        let snapshot = try await store.publish(from: FixturePolicySource(data: Fixture.data("policy.v1")))
        #expect(snapshot.identifier == "office-network")
        #expect(store.current?.revision == 7)
    }
    
    // MARK: - Compile step
    
    @Test
    func `Compilation refuses a policy that bypassed validation`() {
        let overLimit = (0...PolicyLimits.maximumRuleCount).map { PolicyRule.fixture(match: exampleHost, identifier: "r\($0)") }
        let invalid: [[PolicyRule]] = [
            overLimit,
            [.fixture(.deny, match: exampleHost), .fixture(.allow, match: exampleHost)],
            [.fixture(match: PolicyMatch())],
            [.fixture(match: exampleHost, priority: -1)],
            [.fixture(match: PolicyMatch(destinationNetworks: ["192.0.2.1/24"]))],
            [.fixture(match: PolicyMatch(destinationPorts: []))]
        ]
        for rules in invalid {
            #expect(throws: SchemaError.self) {
                try PolicySnapshot(compiling: policy(revision: 1, rules: rules))
            }
        }
        #expect(throws: SchemaError.self) {
            try PolicySnapshot(compiling: policy(revision: 0))
        }
    }
    
    @Test
    func `The violation keeps its schema path`() {
        #expect(throws: SchemaError.invalid(SchemaViolation(path: "$.body.rules[1].identifier", reason: .duplicate))) {
            try PolicySnapshot(compiling: policy(revision: 1, rules: [.fixture(.deny, match: exampleHost), .fixture(.allow, match: exampleHost)]))
        }
    }
    
    @Test
    func `Disabled rules are left out and the rest are in resolution order`() throws {
        let snapshot = try PolicySnapshot(compiling: policy(revision: 1, rules: [
            .fixture(.allow, match: exampleHost, identifier: "low", priority: 10),
            .fixture(.deny, match: exampleHost, enabled: false, identifier: "off", priority: 10_000),
            .fixture(.allow, match: exampleHost, identifier: "b", priority: 50),
            .fixture(.deny, match: exampleHost, identifier: "a", priority: 50),
            .fixture(.allow, match: PolicyMatch(destinationHosts: ["*.example.test"]), identifier: "wide", priority: 50)
        ]))
        #expect(snapshot.orderedRules.map(\.identifier) == ["a", "b", "wide", "low"])
        #expect(snapshot.resolve(exampleFlow) == PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "a"))
    }
    
    @Test
    func `The snapshot decides like the decoded fixture policy`() throws {
        let decoded = try SchemaCodec.decode(SecurityPolicy.self, from: Fixture.data("policy.v1"))
        let snapshot = try PolicySnapshot(compiling: decoded)
        let flows = [
            exampleFlow,
            PolicyFlow.fixture(host: "tracker.example.net", transport: .tcp, port: 443),
            PolicyFlow.fixture(host: "www.example.org", transport: .udp, port: 443),
            PolicyFlow()
        ]
        for flow in flows {
            #expect(snapshot.resolve(flow) == decoded.resolve(flow))
        }
        #expect(snapshot.mode == decoded.mode)
        #expect(snapshot.defaultAction == decoded.defaultAction)
    }
    
    // MARK: - Replay
    
    @Test(arguments: [Int64(1), 4, 5])
    func `A revision not above the active one is refused as stale`(offered: Int64) throws {
        let store = try publishedStore(revision: 5)
        #expect(throws: PolicyPublishError.stale(activeRevision: 5, offeredRevision: offered)) {
            try store.publish(policy(revision: offered, defaultAction: .allow, rules: []))
        }
        #expect(store.current?.revision == 5)
        #expect(store.current?.defaultAction == .deny)
    }
    
    @Test
    func `An older revision under another identifier is refused too`() throws {
        let store = try publishedStore(revision: 5)
        #expect(throws: PolicyPublishError.stale(activeRevision: 5, offeredRevision: 3)) {
            try store.publish(policy(revision: 3, identifier: "other"))
        }
        #expect(store.current?.identifier == "p1")
    }
    
    @Test
    func `A newer revision replaces the snapshot`() throws {
        let store = try publishedStore(revision: 5)
        try store.publish(policy(revision: 6, defaultAction: .allow, rules: [.fixture(.deny, match: exampleHost, identifier: "block")]))
        #expect(store.current?.revision == 6)
        #expect(store.decide(exampleFlow).decision == PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "block"))
    }
    
    // MARK: - No snapshot
    
    @Test
    func `A store with no snapshot denies every flow`() {
        let store = PolicySnapshotStore()
        #expect(store.current == nil)
        #expect(store.decide(exampleFlow).decision == PolicyDecision(action: .deny, reason: .noActivePolicy, ruleIdentifier: nil))
        #expect(store.decide(PolicyFlow()).decision == PolicyDecision(action: .deny, reason: .noActivePolicy, ruleIdentifier: nil))
    }
    
    @Test
    func `A store built with an initial snapshot decides by it`() throws {
        let store = try PolicySnapshotStore(initial: PolicySnapshot(compiling: policy(revision: 3)))
        #expect(store.decide(exampleFlow).decision == PolicyDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "r1"))
    }
    
    // MARK: - Atomic replacement
    
    @Test
    func `A snapshot a reader holds keeps its decision after a newer publish`() throws {
        let store = try publishedStore()
        let held = try #require(store.current)
        try store.publish(policy(revision: 2, rules: [.fixture(.deny, match: exampleHost, identifier: "block")]))
        #expect(held.revision == 1)
        #expect(held.resolve(exampleFlow) == PolicyDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "r1"))
        #expect(store.decide(exampleFlow).decision == PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "block"))
    }
    
    @Test
    func `A decision on a held snapshot ignores a newer publish, and nil is the no-snapshot deny`() throws {
        let store = try publishedStore()
        let held = try #require(store.current)
        try store.publish(policy(revision: 2, rules: [.fixture(.deny, match: exampleHost, identifier: "block")]))
        
        #expect(store.decide(exampleFlow, on: held).decision == PolicyDecision(action: .allow, reason: .ruleMatched, ruleIdentifier: "r1"))
        #expect(store.decide(exampleFlow, on: held).revision == 1)
        #expect(store.decide(exampleFlow).revision == 2)
        #expect(store.decide(exampleFlow, on: nil).decision == PolicyDecision(action: .deny, reason: .noActivePolicy, ruleIdentifier: nil))
    }
    
    static let revisionCount: Int64 = 64
    
    /// Each revision carries its number in every field, so a torn snapshot would mix two numbers.
    private static func tagged(_ revision: Int64) -> SecurityPolicy {
        policy(
            revision: revision,
            identifier: "p\(revision)",
            defaultAction: revision.isMultiple(of: 2) ? .allow : .deny,
            rules: [.fixture(.deny, match: exampleHost, identifier: "r\(revision)")]
        )
    }
    
    private static func isWhole(_ snapshot: PolicySnapshot) -> Bool {
        snapshot.identifier == "p\(snapshot.revision)"
            && snapshot.defaultAction == (snapshot.revision.isMultiple(of: 2) ? .allow : .deny)
            && snapshot.orderedRules.map(\.identifier) == ["r\(snapshot.revision)"]
    }
    
    @Test(arguments: [UInt64(1), 7, 42])
    func `Concurrent publishes and reads see only whole snapshots and end on the newest`(seed: UInt64) async {
        var random = SeededGenerator(seed: seed)
        let revisions = Array(1...Self.revisionCount).shuffled(using: &random)
        let store = PolicySnapshotStore()
        let readerFailures = await withTaskGroup(of: Int.self) { group in
            for revision in revisions {
                group.addTask {
                    // Out-of-order publishers are refused as stale; only the outcome matters here.
                    _ = try? store.publish(Self.tagged(revision))
                    return 0
                }
            }
            for _ in 0..<8 {
                group.addTask {
                    var failures = 0
                    var lastSeen: Int64 = 0
                    for _ in 0..<500 {
                        guard let snapshot = store.current else {
                            continue
                        }
                        if !Self.isWhole(snapshot) || snapshot.revision < lastSeen {
                            failures += 1
                        }
                        lastSeen = snapshot.revision
                    }
                    return failures
                }
            }
            return await group.reduce(0, +)
        }
        #expect(readerFailures == 0)
        #expect(store.current?.revision == Self.revisionCount)
        #expect(store.current.map(Self.isWhole) == true)
    }
}
