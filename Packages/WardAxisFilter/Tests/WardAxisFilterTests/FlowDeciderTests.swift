//
//  FlowDeciderTests.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisCore
import WardAxisFilter
import WardAxisPolicy

let curlIdentity = ApplicationIdentity(
    signingIdentifier: "com.apple.curl",
    teamIdentifier: nil,
    isPlatformBinary: true,
    bundleIdentifier: nil
)

let curlToken = Data(repeating: 0x01, count: AuditTokenIdentityResolver.auditTokenSize)
let otherToken = Data(repeating: 0x02, count: AuditTokenIdentityResolver.auditTokenSize)
let safariToken = Data(repeating: 0x03, count: AuditTokenIdentityResolver.auditTokenSize)

let safariIdentity = ApplicationIdentity(
    signingIdentifier: "com.apple.Safari",
    teamIdentifier: nil,
    isPlatformBinary: true,
    bundleIdentifier: "com.apple.Safari"
)

let denyCurl = PolicyRule(
    identifier: "deny-curl",
    priority: 100,
    enabled: true,
    audit: false,
    action: .deny,
    match: PolicyMatch(application: ApplicationMatcher(signingIdentifier: "com.apple.curl", teamIdentifier: nil, isPlatformBinary: true))
)

func curlPolicy(_ mode: PolicyMode, revision: Int64 = 2) -> SecurityPolicy {
    SecurityPolicy(identifier: "test-app-deny", revision: revision, mode: mode, defaultAction: .allow, rules: [denyCurl])
}

func vendor(_ value: Any) -> ProviderPolicyDocument {
    ProviderPolicyDocument(providerConfiguration: [ProviderPolicyConfiguration.policyKey: value])
}

func vendor(encoding policy: SecurityPolicy) throws -> ProviderPolicyDocument {
    try vendor(SchemaCodec.encode(policy))
}

/// One byte over the bound that `SchemaCodec` reads.
let oversizeDocument = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1)

/// Revision 0 in an otherwise valid document: encoding refuses an invalid policy.
func invalidPolicyDocument() throws -> Data {
    let valid = try SchemaCodec.encode(curlPolicy(.enforce, revision: 9))
    let invalid = Data(String(decoding: valid, as: UTF8.self).replacingOccurrences(of: "\"revision\":9", with: "\"revision\":0").utf8)
    try #require(invalid != valid)
    return invalid
}

func observation(token: Data?, host: String? = "www.example.test") -> FilterFlowObservation {
    FilterFlowObservation(
        direction: .outbound,
        remoteHostname: host,
        remoteEndpoint: .address(bytes: [192, 0, 2, 10], port: 443),
        localPort: 50_123,
        socketProtocol: Int32(IPPROTO_TCP),
        auditToken: token
    )
}

/// A lookup that knows some processes, counts its calls and validity checks, and can
/// mark a process as no longer validly signed.
final class FakeLookup: Sendable {
    private let calls = Mutex(0)
    private let checks = Mutex(0)
    private let invalidated = Mutex(Set<Data>())
    private let known: [Data: ApplicationIdentity]
    
    init(_ known: [Data: ApplicationIdentity] = [curlToken: curlIdentity, safariToken: safariIdentity]) {
        self.known = known
    }
    
    var callCount: Int {
        calls.withLock { $0 }
    }
    
    var validityCheckCount: Int {
        checks.withLock { $0 }
    }
    
    func invalidate(_ token: Data) {
        invalidated.withLock { _ = $0.insert(token) }
    }
    
    func callAsFunction(_ token: Data) -> ResolvedCode {
        calls.withLock { $0 += 1 }
        guard let identity = known[token] else {
            return .unresolved
        }
        return ResolvedCode(identity: identity) { [self] in
            checks.withLock { $0 += 1 }
            return !invalidated.withLock { $0.contains(token) }
        }
    }
}

func decider(lookup: FakeLookup = FakeLookup()) -> FlowDecider {
    FlowDecider(resolver: AuditTokenIdentityResolver(lookup: { lookup($0) }))
}

@Suite("Flow decider")
struct FlowDeciderTests {
    @Test
    func `A deny rule for a test app drops that app's flow`() throws {
        let decider = decider()
        try decider.store.publish(curlPolicy(.enforce))
        
        let verdict = decider.decide(observation(token: curlToken))
        
        #expect(verdict.appliedAction == .deny)
        #expect(verdict.decision.ruleIdentifier == "deny-curl")
        #expect(verdict.revision == 2)
    }
    
    @Test
    func `Another app is allowed by the default action`() throws {
        let decider = decider()
        try decider.store.publish(curlPolicy(.enforce))
        
        #expect(decider.decide(observation(token: safariToken)).appliedAction == .allow)
        // No readable signature: the application deny fails closed (ADR 0016 D3).
        #expect(decider.decide(observation(token: otherToken)).appliedAction == .deny)
    }
    
    @Test
    func `In audit the deny is recorded in the buffer and the flow is allowed`() throws {
        let decider = decider()
        try decider.store.publish(curlPolicy(.audit))
        
        let verdict = decider.decide(observation(token: curlToken))
        let drain = decider.auditBuffer.drain()
        
        #expect(verdict.appliedAction == .allow)
        #expect(drain.verdicts == [verdict])
        #expect(drain.verdicts.first?.decision.action == .deny)
    }
    
    @Test
    func `The audit baseline allows every flow and records nothing`() {
        let decider = decider()
        ProviderPolicyLoader.load(.absent, into: decider.store)
        
        #expect(decider.decide(observation(token: curlToken)).appliedAction == .allow)
        #expect(decider.decide(.unreadable).appliedAction == .allow)
        #expect(decider.auditBuffer.drain().verdicts.isEmpty)
    }
    
    @Test
    func `With no snapshot every flow is dropped`() {
        let decider = decider()
        
        #expect(decider.decide(observation(token: otherToken)).appliedAction == .deny)
        #expect(decider.decide(observation(token: otherToken)).revision == nil)
    }
    
    @Test(arguments: [nil, Data(), Data(repeating: 0x01, count: 31), Data(repeating: 0x01, count: 33)])
    func `A missing or malformed audit token applies a deny rule`(token: Data?) throws {
        let lookup = FakeLookup()
        let decider = decider(lookup: lookup)
        try decider.store.publish(curlPolicy(.enforce))
        
        // The deny names an application; an unknown application fails closed to it.
        #expect(decider.decide(observation(token: token)).appliedAction == .deny)
        #expect(lookup.callCount == 0)
    }
    
    @Test
    func `An unknown application never earns an allow rule`() throws {
        let allowCurl = PolicyRule(
            identifier: "allow-curl",
            priority: 100,
            enabled: true,
            audit: false,
            action: .allow,
            match: denyCurl.match
        )
        let policy = SecurityPolicy(identifier: "allow-only-curl", revision: 2, mode: .enforce, defaultAction: .deny, rules: [allowCurl])
        let decider = decider()
        try decider.store.publish(policy)
        
        #expect(decider.decide(observation(token: curlToken)).appliedAction == .allow)
        #expect(decider.decide(observation(token: otherToken)).appliedAction == .deny)
        #expect(decider.decide(observation(token: nil)).appliedAction == .deny)
        #expect(decider.decide(.unreadable).appliedAction == .deny)
    }
    
    @Test
    func `A restart on a new decider drops the last policy when none is saved`() throws {
        let first = decider()
        try first.store.publish(curlPolicy(.enforce))
        #expect(first.decide(observation(token: curlToken)).appliedAction == .deny)
        
        // The provider builds a new decider on each start (ADR 0027 D2).
        let restarted = decider()
        #expect(ProviderPolicyLoader.load(.absent, into: restarted.store) == .baseline)
        #expect(restarted.decide(observation(token: curlToken)).appliedAction == .allow)
    }
}
