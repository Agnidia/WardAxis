//
//  DNSPolicyLifecycleTests.swift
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

private let blockedName = ["blocked", "wardaxis", "test"]
private let otherName = ["example", "com"]

private func lifecycle() -> DNSPolicyLifecycle {
    DNSPolicyLifecycle()
}

private func configuration(_ policy: SecurityPolicy) throws -> ProviderPolicyDocument {
    try configuration(SchemaCodec.encode(policy))
}

private func configuration(_ value: Any) -> ProviderPolicyDocument {
    ProviderPolicyDocument(providerConfiguration: [ProviderPolicyConfiguration.policyKey: value])
}

private func enforcing(denying host: String, revision: Int64 = 2) -> SecurityPolicy {
    policy([denyHost(host)], revision: revision)
}

private func verdict(of lifecycle: DNSPolicyLifecycle, _ labels: [String], application: FlowApplication = .unknown) throws -> DNSQueryVerdict? {
    try lifecycle.decide(query(labels), application: application)
}

private func expectBlock(_ lifecycle: DNSPolicyLifecycle, _ labels: [String], sourceLocation: SourceLocation = #_sourceLocation) throws {
    #expect(try verdict(of: lifecycle, labels)?.isBlock == true, sourceLocation: sourceLocation)
}

private func expectForward(_ lifecycle: DNSPolicyLifecycle, _ labels: [String], sourceLocation: SourceLocation = #_sourceLocation) throws {
    #expect(try verdict(of: lifecycle, labels)?.isForward == true, sourceLocation: sourceLocation)
}

/// A valid document with `schemaVersion` raised, as a newer app would write it.
private func newerSchemaDocument() throws -> Data {
    let json = try #require(String(data: SchemaCodec.encode(enforcing(denying: "blocked.wardaxis.test")), encoding: .utf8))
    let newer = json.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":999")
    try #require(newer != json)
    return Data(newer.utf8)
}

private let configured = DNSResolverEndpoint(address: "1.1.1.1", port: 53)
private let secondary = DNSResolverEndpoint(address: "9.9.9.9", port: 53)
private let replacement = DNSResolverEndpoint(address: "2620:fe::fe", port: 5353)

private func resolving(via resolvers: [DNSResolverEndpoint]?, denying host: String = "blocked.wardaxis.test", revision: Int64 = 2) -> SecurityPolicy {
    policy([denyHost(host)], revision: revision, dnsResolvers: resolvers)
}

private let oversizeDocument = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1)

enum RefusedConfiguration: CaseIterable, Sendable {
    case malformedBytes, emptyDocument, oversize, stringValue, numberValue, nestedDictionary, nullValue
    
    var configuration: ProviderPolicyDocument {
        switch self {
        case .malformedBytes: ProviderPolicyDocumentFixture.saved(Data("not json".utf8))
        case .emptyDocument: ProviderPolicyDocumentFixture.saved(Data())
        case .oversize: ProviderPolicyDocumentFixture.saved(oversizeDocument)
        case .stringValue: ProviderPolicyDocumentFixture.saved("not data")
        case .numberValue: ProviderPolicyDocumentFixture.saved(42)
        case .nestedDictionary: ProviderPolicyDocumentFixture.saved(["nested": true])
        case .nullValue: ProviderPolicyDocumentFixture.saved(NSNull())
        }
    }
}

private enum ProviderPolicyDocumentFixture {
    static func saved(_ value: Any) -> ProviderPolicyDocument {
        ProviderPolicyDocument(providerConfiguration: [ProviderPolicyConfiguration.policyKey: value])
    }
}

/// TB4 and TB10: a policy that is missing, refused or unreadable never leaves the proxy forwarding by accident.
@Suite("DNS policy lifecycle")
struct DNSPolicyLifecycleTests {
    // MARK: - Start
    
    @Test
    func `A lifecycle that never started decides nothing`() throws {
        let lifecycle = lifecycle()
        
        #expect(try verdict(of: lifecycle, otherName) == nil)
        #expect(lifecycle.auditBuffer == nil)
    }
    
    @Test(arguments: [0, 1, 2])
    func `Start with no document runs the audit baseline and forwards every query`(variant: Int) throws {
        let lifecycle = lifecycle()
        let providerConfiguration: [String: Any]? = [nil, [:], ["other": Data()]][variant]
        
        #expect(lifecycle.start(ProviderPolicyDocument(providerConfiguration: providerConfiguration)) == .baseline)
        
        try expectForward(lifecycle, otherName)
        try expectForward(lifecycle, blockedName)
        try expectForward(lifecycle, ["a.b", "example"])
        #expect(try #require(lifecycle.auditBuffer).drain().verdicts.isEmpty)
    }
    
    @Test
    func `Start with a valid document enforces it`() throws {
        let lifecycle = lifecycle()
        
        let outcome = try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        
        #expect(outcome == .saved(identifier: "dns-test", revision: 2))
        try expectBlock(lifecycle, blockedName)
        try expectForward(lifecycle, otherName)
    }
    
    @Test
    func `Given a blocked domain in the saved policy, when it is queried, then it is blocked and example.com is forwarded`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        
        let blocked = try #require(try verdict(of: lifecycle, blockedName))
        
        #expect(blocked.isBlock)
        #expect(blocked.policyVerdict.decision.ruleIdentifier == "deny-host")
        try expectForward(lifecycle, otherName)
        try expectBlock(lifecycle, ["BLOCKED", "WardAxis", "TEST"])
    }
    
    @Test
    func `Start with an audit-mode document forwards and records the denial`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(policy([denyHost("blocked.wardaxis.test")], mode: .audit)))
        
        try expectForward(lifecycle, blockedName)
        
        let drain = try #require(lifecycle.auditBuffer).drain()
        #expect(drain.verdicts.count == 1)
        #expect(drain.verdicts.first?.decision.action == .deny)
    }
    
    // MARK: - Refused documents fail closed (N3)
    
    @Test(arguments: RefusedConfiguration.allCases)
    func `Start with a refused document blocks every query`(refused: RefusedConfiguration) throws {
        let lifecycle = lifecycle()
        
        guard case .refused = lifecycle.start(refused.configuration) else {
            Issue.record("Expected a refused document for \(refused)")
            return
        }
        
        try expectBlock(lifecycle, otherName)
        try expectBlock(lifecycle, blockedName)
        try expectBlock(lifecycle, ["a.b", "example"])
    }
    
    @Test
    func `Start with a document of schema version 999 blocks every query`() throws {
        let lifecycle = lifecycle()
        
        guard case .refused(.invalid) = try lifecycle.start(configuration(newerSchemaDocument())) else {
            Issue.record("Expected a refused document")
            return
        }
        
        try expectBlock(lifecycle, otherName)
    }
    
    @Test
    func `Start with a not-Data value reports it as such`() {
        #expect(lifecycle().start(configuration("a string")) == .refused(.notData))
    }
    
    @Test
    func `Start with an invalid policy never enforces part of it`() throws {
        let valid = try SchemaCodec.encode(enforcing(denying: "blocked.wardaxis.test"))
        let json = try #require(String(data: valid, encoding: .utf8))
        let invalid = json.replacingOccurrences(of: "\"revision\":2", with: "\"revision\":0")
        try #require(invalid != json)
        let lifecycle = lifecycle()
        
        guard case .refused(.invalid) = lifecycle.start(configuration(Data(invalid.utf8))) else {
            Issue.record("Expected a refused document")
            return
        }
        
        try expectBlock(lifecycle, otherName)
    }
    
    @Test
    func `A lifecycle that starts denying all blocks every query`() throws {
        let lifecycle = lifecycle()
        
        lifecycle.startDenyingAll()
        
        try expectBlock(lifecycle, otherName)
        try expectBlock(lifecycle, blockedName)
        #expect(lifecycle.auditBuffer != nil)
    }
    
    @Test
    func `A lifecycle that started denying all takes a valid document`() throws {
        let lifecycle = lifecycle()
        lifecycle.startDenyingAll()
        
        let outcome = try lifecycle.update(configuration(enforcing(denying: "blocked.wardaxis.test")))
        
        #expect(outcome == .saved(identifier: "dns-test", revision: 2))
        try expectBlock(lifecycle, blockedName)
        try expectForward(lifecycle, otherName)
    }
    
    // MARK: - Update
    
    @Test
    func `An update with a newer revision applies`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test", revision: 2)))
        
        let outcome = try lifecycle.update(configuration(enforcing(denying: "other.wardaxis.test", revision: 3)))
        
        #expect(outcome == .saved(identifier: "dns-test", revision: 3))
        try expectForward(lifecycle, blockedName)
        try expectBlock(lifecycle, ["other", "wardaxis", "test"])
    }
    
    @Test
    func `An update from the baseline to an enforcing policy applies`() throws {
        let lifecycle = lifecycle()
        lifecycle.start(.absent)
        try expectForward(lifecycle, blockedName)
        
        try lifecycle.update(configuration(enforcing(denying: "blocked.wardaxis.test")))
        
        try expectBlock(lifecycle, blockedName)
    }
    
    @Test
    func `An update with an older revision is refused as a replay and the old policy stays`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test", revision: 5)))
        
        let outcome = try lifecycle.update(configuration(enforcing(denying: "other.wardaxis.test", revision: 4)))
        
        #expect(outcome == .replayRefused(activeRevision: 5, offeredRevision: 4))
        try expectBlock(lifecycle, blockedName)
        try expectForward(lifecycle, ["other", "wardaxis", "test"])
    }
    
    @Test
    func `An update that replays an older document that allows everything keeps the denying policy`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test", revision: 5)))
        
        let outcome = try lifecycle.update(configuration(policy([], revision: 2)))
        
        #expect(outcome == .replayRefused(activeRevision: 5, offeredRevision: 2))
        try expectBlock(lifecycle, blockedName)
    }
    
    @Test
    func `An update with the same revision changes nothing`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test", revision: 5)))
        
        let same = try lifecycle.update(configuration(enforcing(denying: "blocked.wardaxis.test", revision: 5)))
        let changedWithoutNewRevision = try lifecycle.update(configuration(enforcing(denying: "other.wardaxis.test", revision: 5)))
        
        #expect(same == .unchanged)
        #expect(changedWithoutNewRevision == .unchanged)
        try expectBlock(lifecycle, blockedName)
        try expectForward(lifecycle, ["other", "wardaxis", "test"])
    }
    
    @Test
    func `A removed document resets to the baseline`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        try expectBlock(lifecycle, blockedName)
        
        #expect(lifecycle.update(.absent) == .resetToBaseline)
        
        try expectForward(lifecycle, blockedName)
        try expectForward(lifecycle, otherName)
    }
    
    @Test
    func `A removed document on the baseline changes nothing`() {
        let lifecycle = lifecycle()
        lifecycle.start(.absent)
        
        #expect(lifecycle.update(.absent) == .unchanged)
        #expect(lifecycle.update(ProviderPolicyDocument(providerConfiguration: [:])) == .unchanged)
    }
    
    @Test
    func `A refused update blocks every query`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        try expectForward(lifecycle, otherName)
        
        guard case .refused = lifecycle.update(configuration(Data("not json".utf8))) else {
            Issue.record("Expected a refused update")
            return
        }
        
        try expectBlock(lifecycle, otherName)
        try expectBlock(lifecycle, blockedName)
    }
    
    @Test
    func `An update with a value that is not Data blocks every query`() throws {
        let lifecycle = lifecycle()
        lifecycle.start(.absent)
        
        #expect(lifecycle.update(configuration("a string")) == .refused(.notData))
        
        try expectBlock(lifecycle, otherName)
    }
    
    @Test
    func `An update with a newer schema version blocks every query`() throws {
        let lifecycle = lifecycle()
        lifecycle.start(.absent)
        
        guard case .refused(.invalid) = try lifecycle.update(configuration(newerSchemaDocument())) else {
            Issue.record("Expected a refused update")
            return
        }
        
        try expectBlock(lifecycle, otherName)
    }
    
    @Test
    func `A valid document after a refused one is applied`() throws {
        let lifecycle = lifecycle()
        lifecycle.start(.absent)
        lifecycle.update(configuration(Data("not json".utf8)))
        try expectBlock(lifecycle, otherName)
        
        try lifecycle.update(configuration(enforcing(denying: "blocked.wardaxis.test", revision: 3)))
        
        try expectBlock(lifecycle, blockedName)
        try expectForward(lifecycle, otherName)
    }
    
    @Test
    func `A reset or a refusal keeps the audit buffer of the provider`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(policy([denyHost("blocked.wardaxis.test")], mode: .audit)))
        let buffer = try #require(lifecycle.auditBuffer)
        try expectForward(lifecycle, blockedName)
        
        lifecycle.update(.absent)
        #expect(lifecycle.auditBuffer === buffer)
        lifecycle.update(configuration("a string"))
        #expect(lifecycle.auditBuffer === buffer)
        
        #expect(buffer.drain().verdicts.count == 1)
    }
    
    @Test
    func `An audit verdict decided after a reset lands in the same buffer`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(policy([denyHost("blocked.wardaxis.test")], mode: .audit, revision: 5)))
        let buffer = try #require(lifecycle.auditBuffer)
        lifecycle.update(.absent)
        
        try lifecycle.update(configuration(policy([denyHost("blocked.wardaxis.test")], mode: .audit, revision: 2)))
        try expectForward(lifecycle, blockedName)
        
        #expect(buffer.drain().verdicts.count == 1)
    }
    
    // MARK: - Stop and order
    
    @Test
    func `An update before start does nothing and does not start the provider`() throws {
        let lifecycle = lifecycle()
        
        #expect(try lifecycle.update(configuration(enforcing(denying: "blocked.wardaxis.test"))) == nil)
        #expect(lifecycle.update(.absent) == nil)
        
        #expect(try verdict(of: lifecycle, otherName) == nil)
        #expect(lifecycle.auditBuffer == nil)
    }
    
    @Test
    func `A decision after stop is nil`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        
        let drained = lifecycle.stop()
        
        #expect(drained != nil)
        #expect(try verdict(of: lifecycle, blockedName) == nil)
        #expect(try verdict(of: lifecycle, otherName) == nil)
        #expect(lifecycle.auditBuffer == nil)
    }
    
    @Test
    func `A late update after stop does not restart the provider`() throws {
        let lifecycle = lifecycle()
        lifecycle.start(.absent)
        lifecycle.stop()
        
        #expect(try lifecycle.update(configuration(enforcing(denying: "blocked.wardaxis.test"))) == nil)
        
        #expect(try verdict(of: lifecycle, blockedName) == nil)
    }
    
    @Test
    func `Stop on a lifecycle that is not running returns nothing`() {
        #expect(lifecycle().stop() == nil)
    }
    
    @Test
    func `Stop returns the buffer with its last verdicts`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(policy([denyHost("blocked.wardaxis.test")], mode: .audit)))
        try expectForward(lifecycle, blockedName)
        
        let buffer = try #require(lifecycle.stop())
        
        #expect(buffer.drain().verdicts.count == 1)
    }
    
    @Test
    func `A restart replaces the policy`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        try expectBlock(lifecycle, blockedName)
        
        lifecycle.start(.absent)
        
        try expectForward(lifecycle, blockedName)
        lifecycle.startDenyingAll()
        try expectBlock(lifecycle, otherName)
    }
    
    @Test
    func `Two lifecycles share no state, so one provider session cannot decide for another`() throws {
        let first = lifecycle()
        let second = lifecycle()
        try first.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        second.start(.absent)
        
        try expectBlock(first, blockedName)
        try expectForward(second, blockedName)
        first.stop()
        try expectForward(second, blockedName)
        #expect(try verdict(of: first, blockedName) == nil)
    }
    
    @Test
    func `A restart after stop decides again`() throws {
        let lifecycle = lifecycle()
        lifecycle.start(.absent)
        lifecycle.stop()
        
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        
        try expectBlock(lifecycle, blockedName)
    }
    
    // MARK: - The application
    
    @Test
    func `The application reaches the decision, so an application rule applies`() throws {
        let denyCurl = rule(.deny, match: PolicyMatch(application: curlMatcher), identifier: "deny-curl")
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(policy([denyCurl])))
        
        #expect(try verdict(of: lifecycle, otherName, application: curlApplication)?.isBlock == true)
        #expect(try verdict(of: lifecycle, otherName, application: safariApplication)?.isForward == true)
        #expect(try verdict(of: lifecycle, otherName, application: .unknown)?.isBlock == true)
    }
    
    // MARK: - Aliases (ADR 0035 D5)
    
    private let aliasedAnswer = Result { try answerMessage(["app", "example"], cnames: [["blocked", "wardaxis", "test"]], addresses: 1) }
    
    @Test
    func `A decision is nil before start and after stop, so the caller drops the query`() throws {
        let lifecycle = lifecycle()
        #expect(lifecycle.decision(for: .unknown) == nil)
        
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        #expect(lifecycle.decision(for: .unknown) != nil)
        lifecycle.stop()
        #expect(lifecycle.decision(for: .unknown) == nil)
    }
    
    @Test
    func `A policy update applies to the aliases of the next answer at once`() throws {
        let lifecycle = lifecycle()
        let answer = try aliasedAnswer.get()
        try lifecycle.start(configuration(enforcing(denying: "other.wardaxis.test", revision: 2)))
        #expect(try #require(lifecycle.decision(for: .unknown)).decide(answer: answer) == .forward)
        
        try lifecycle.update(configuration(enforcing(denying: "blocked.wardaxis.test", revision: 3)))
        
        #expect(try #require(lifecycle.decision(for: .unknown)).decide(answer: answer).blockedVerdict != nil)
    }
    
    @Test(arguments: RefusedConfiguration.allCases)
    func `A refused document blocks the aliases of every answer`(refused: RefusedConfiguration) throws {
        let lifecycle = lifecycle()
        lifecycle.start(refused.configuration)
        
        let decision = try #require(lifecycle.decision(for: .unknown))
        #expect(try decision.decide(answer: aliasedAnswer.get()).blockedVerdict != nil)
    }
    
    @Test
    func `A decision keeps the decider it was made on when the policy is swapped under it`() throws {
        let lifecycle = lifecycle()
        let answer = try answerMessage(["app", "example"], cnames: [["edge", "example", "com"]])
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        let before = try #require(lifecycle.decision(for: .unknown))
        #expect(before.decide(answer: answer) == .forward)
        
        lifecycle.update(configuration("not data"))
        
        #expect(before.decide(answer: answer) == .forward)
        #expect(try before.decide(query(otherName)).isForward)
        let after = try #require(lifecycle.decision(for: .unknown))
        #expect(after.decide(answer: answer).blockedVerdict != nil)
        #expect(try after.decide(query(otherName)).isBlock)
    }
    
    @Test
    func `The application of a decision is the one it was made for`() throws {
        let denyCurl = rule(.deny, match: PolicyMatch(application: curlMatcher), identifier: "deny-curl")
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(policy([denyCurl])))
        let answer = try aliasedAnswer.get()
        
        let curl = try #require(lifecycle.decision(for: curlApplication))
        let safari = try #require(lifecycle.decision(for: safariApplication))
        
        #expect(try curl.decide(query(otherName)).isBlock)
        #expect(curl.decide(answer: answer).blockedVerdict != nil)
        #expect(try safari.decide(query(otherName)).isForward)
        #expect(safari.decide(answer: answer) == .forward)
    }
    
    // MARK: - Concurrency
    
    @Test
    func `Decisions during updates always return a verdict and never a torn state`() async throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(enforcing(denying: "blocked.wardaxis.test", revision: 2)))
        let message = try query(blockedName)
        let policies = (3...40).map { enforcing(denying: "blocked.wardaxis.test", revision: Int64($0)) }
        
        let missing = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    (0..<300).count { _ in lifecycle.decide(message, application: .unknown) == nil }
                }
            }
            group.addTask {
                for (index, policy) in policies.enumerated() {
                    lifecycle.update(index.isMultiple(of: 5) ? .absent : ((try? configuration(policy)) ?? .absent))
                    if index.isMultiple(of: 7) {
                        lifecycle.update(configuration("not data"))
                    }
                }
                return 0
            }
            return await group.reduce(0, +)
        }
        
        #expect(missing == 0)
    }
    
    // MARK: - Upstream resolver (ADR 0036 D1)
    
    @Test
    func `A decision configures the first resolver, the rest being reserved for failover`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(resolving(via: [configured, secondary])))
        
        #expect(try #require(lifecycle.decision(for: .unknown)).upstreamChoice == .configured(configured))
    }
    
    @Test
    func `A decision configures a resolver whatever the application and whatever the verdict`() throws {
        let denyCurl = rule(.deny, match: PolicyMatch(application: curlMatcher), identifier: "deny-curl")
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(policy([denyCurl], dnsResolvers: [configured])))
        
        let curl = try #require(lifecycle.decision(for: curlApplication))
        let safari = try #require(lifecycle.decision(for: safariApplication))
        
        #expect(try curl.decide(query(otherName)).isBlock)
        #expect(try safari.decide(query(otherName)).isForward)
        #expect(curl.upstreamChoice == .configured(configured))
        #expect(safari.upstreamChoice == .configured(configured))
    }
    
    @Test
    func `The audit baseline and a policy without resolvers keep the addressed resolver`() throws {
        let baseline = lifecycle()
        baseline.start(.absent)
        let plain = lifecycle()
        try plain.start(configuration(enforcing(denying: "blocked.wardaxis.test")))
        
        #expect(try #require(baseline.decision(for: .unknown)).upstreamChoice == .addressed)
        #expect(try #require(plain.decision(for: .unknown)).upstreamChoice == .addressed)
    }
    
    @Test
    func `A lifecycle that starts denying all contacts no resolver`() throws {
        let lifecycle = lifecycle()
        lifecycle.startDenyingAll()
        
        let decision = try #require(lifecycle.decision(for: .unknown))
        
        #expect(decision.upstreamChoice == .none)
        #expect(try decision.decide(query(otherName)).isBlock)
    }
    
    @Test(arguments: RefusedConfiguration.allCases)
    func `A refused document contacts no resolver, so a blocked query has nowhere to go`(refused: RefusedConfiguration) throws {
        let lifecycle = lifecycle()
        lifecycle.start(refused.configuration)
        
        let decision = try #require(lifecycle.decision(for: .unknown))
        
        #expect(decision.upstreamChoice == .none)
        #expect(try decision.decide(query(otherName)).isBlock)
    }
    
    @Test
    func `A policy with a refused resolver contacts none and blocks every query`() throws {
        let json = try #require(String(data: SchemaCodec.encode(resolving(via: [configured])), encoding: .utf8))
        let tampered = json.replacingOccurrences(of: "\"address\":\"1.1.1.1\"", with: "\"address\":\"resolver.example.com\"")
        try #require(tampered != json)
        let lifecycle = lifecycle()
        
        guard case .refused(.invalid) = lifecycle.start(configuration(Data(tampered.utf8))) else {
            Issue.record("Expected a refused document")
            return
        }
        
        let decision = try #require(lifecycle.decision(for: .unknown))
        #expect(decision.upstreamChoice == .none)
        #expect(try decision.decide(query(otherName)).isBlock)
    }
    
    @Test
    func `An update with a newer revision changes the resolver for the next decision only`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(resolving(via: [configured], denying: "blocked.wardaxis.test", revision: 2)))
        let before = try #require(lifecycle.decision(for: .unknown))
        
        let outcome = try lifecycle.update(configuration(resolving(via: [replacement], denying: "other.wardaxis.test", revision: 3)))
        
        #expect(outcome == .saved(identifier: "dns-test", revision: 3))
        let after = try #require(lifecycle.decision(for: .unknown))
        #expect(after.upstreamChoice == .configured(replacement))
        // One query, one revision: the old decision decides by the old rules and sends to the old resolver.
        #expect(before.upstreamChoice == .configured(configured))
        #expect(before.isCurrent)
        #expect(try before.decide(query(blockedName)).isBlock)
        #expect(try before.decide(query(["other", "wardaxis", "test"])).isForward)
        #expect(try after.decide(query(blockedName)).isForward)
        #expect(try after.decide(query(["other", "wardaxis", "test"])).isBlock)
    }
    
    @Test
    func `An update can add and remove the resolver`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(resolving(via: nil, revision: 2)))
        #expect(try #require(lifecycle.decision(for: .unknown)).upstreamChoice == .addressed)
        
        try lifecycle.update(configuration(resolving(via: [configured], revision: 3)))
        #expect(try #require(lifecycle.decision(for: .unknown)).upstreamChoice == .configured(configured))
        
        try lifecycle.update(configuration(resolving(via: nil, revision: 4)))
        #expect(try #require(lifecycle.decision(for: .unknown)).upstreamChoice == .addressed)
    }
    
    @Test
    func `The same revision with another resolver changes nothing`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(resolving(via: [configured], revision: 5)))
        
        let outcome = try lifecycle.update(configuration(resolving(via: [replacement], revision: 5)))
        
        #expect(outcome == .unchanged)
        #expect(try #require(lifecycle.decision(for: .unknown)).upstreamChoice == .configured(configured))
    }
    
    @Test
    func `A replayed older revision cannot move the resolver back`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(resolving(via: [configured], revision: 5)))
        
        let outcome = try lifecycle.update(configuration(resolving(via: [replacement], revision: 4)))
        
        #expect(outcome == .replayRefused(activeRevision: 5, offeredRevision: 4))
        #expect(try #require(lifecycle.decision(for: .unknown)).upstreamChoice == .configured(configured))
    }
    
    @Test
    func `A refused update takes the resolver away from new decisions and leaves the old decision stale`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(resolving(via: [configured])))
        let before = try #require(lifecycle.decision(for: .unknown))
        
        lifecycle.update(configuration(Data("not json".utf8)))
        
        let after = try #require(lifecycle.decision(for: .unknown))
        #expect(after.upstreamChoice == .none)
        #expect(try after.decide(query(otherName)).isBlock)
        #expect(before.upstreamChoice == .configured(configured))
        #expect(!before.isCurrent)
    }
    
    @Test
    func `A removed document resets to a baseline that keeps the addressed resolver`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(resolving(via: [configured])))
        let before = try #require(lifecycle.decision(for: .unknown))
        
        #expect(lifecycle.update(.absent) == .resetToBaseline)
        
        #expect(try #require(lifecycle.decision(for: .unknown)).upstreamChoice == .addressed)
        #expect(before.upstreamChoice == .configured(configured))
        #expect(!before.isCurrent)
    }
    
    @Test
    func `A stop leaves no decision, and a decision taken before it keeps its resolver but is no longer current`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(resolving(via: [configured])))
        let before = try #require(lifecycle.decision(for: .unknown))
        
        lifecycle.stop()
        
        #expect(lifecycle.decision(for: .unknown) == nil)
        #expect(before.upstreamChoice == .configured(configured))
        #expect(!before.isCurrent)
    }
    
    @Test
    func `An audit policy applies no resolver, since it never changes traffic`() throws {
        let lifecycle = lifecycle()
        try lifecycle.start(configuration(policy([denyHost("blocked.wardaxis.test")], mode: .audit, dnsResolvers: [configured])))
        
        let decision = try #require(lifecycle.decision(for: .unknown))
        
        #expect(decision.upstreamChoice == .addressed)
        #expect(try decision.decide(query(blockedName)).isForward)
    }
}
