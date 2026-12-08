//
//  ProviderPolicyLoaderTests.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicy
import WardAxisPolicyTestSupport

private func resolverPolicy(_ resolvers: [DNSResolverEndpoint]?, revision: Int64 = 2) -> SecurityPolicy {
    SecurityPolicy(
        identifier: "test-app-deny",
        revision: revision,
        mode: .enforce,
        defaultAction: .allow,
        rules: [PolicyRule.denyCurl],
        dnsResolvers: resolvers
    )
}

private let cloudflare = DNSResolverEndpoint(address: "1.1.1.1", port: 53)
private let quad9 = DNSResolverEndpoint(address: "9.9.9.9", port: 53)

@Suite("Provider policy loader")
struct ProviderPolicyLoaderTests {
    @Test
    func `A valid saved policy is published`() throws {
        let store = PolicySnapshotStore()
        let document = try SchemaCodec.encode(SecurityPolicy.denyingCurl(.enforce))
        
        let outcome = ProviderPolicyLoader.load(ProviderPolicyDocument.saved(document), into: store)
        
        #expect(outcome == .saved(identifier: "test-app-deny", revision: 2))
        #expect(store.current?.mode == .enforce)
    }
    
    @Test
    func `The baseline is an audit policy that allows, at the lowest revision`() throws {
        let snapshot = try PolicySnapshot(compiling: ProviderPolicyLoader.baseline)
        
        #expect(snapshot.mode == .audit)
        #expect(snapshot.defaultAction == .allow)
        #expect(snapshot.revision == 1)
    }
    
    @Test
    func `No configuration or no policy key starts on the baseline`() {
        for configuration in [nil, [:], ["other": Data()]] as [[String: Any]?] {
            let store = PolicySnapshotStore()
            
            #expect(ProviderPolicyLoader.load(ProviderPolicyDocument(providerConfiguration: configuration), into: store) == .baseline)
            #expect(store.current?.identifier == ProviderPolicyLoader.baseline.identifier)
        }
    }
    
    @Test(arguments: ["a string", 42, ["nested": true]] as [any Sendable])
    func `A policy value that is not data publishes nothing`(value: any Sendable) {
        let store = PolicySnapshotStore()
        
        #expect(ProviderPolicyLoader.load(ProviderPolicyDocument.saved(value), into: store) == .refused(.notData))
        #expect(store.current == nil)
    }
    
    @Test
    func `Malformed and oversize documents publish nothing`() {
        let documents = [
            Data(),
            Data("not json".utf8),
            Data("{\"schema\":\"securityPolicy\"}".utf8),
            ProviderPolicyDocument.oversizeBytes
        ]
        for document in documents {
            let store = PolicySnapshotStore()
            let outcome = ProviderPolicyLoader.load(ProviderPolicyDocument.saved(document), into: store)
            
            guard case .refused(.invalid) = outcome else {
                Issue.record("Expected a refused document, got \(outcome)")
                continue
            }
            #expect(store.current == nil)
        }
    }
    
    @Test
    func `An invalid policy publishes nothing, never enforcing it`() throws {
        let duplicate = SecurityPolicy(identifier: "dup", revision: 5, mode: .enforce, defaultAction: .deny, rules: [PolicyRule.denyCurl, PolicyRule.denyCurl])
        let document = try SchemaCodec.encode(SecurityPolicy.denyingCurl(.enforce))
        // Encoding refuses an invalid policy, so the duplicate is spliced into a valid document.
        let json = try #require(String(data: document, encoding: .utf8))
        let rule = try #require(json.range(of: "\"rules\":[")).upperBound
        let ruleEnd = try #require(json.range(of: "]}", range: rule..<json.endIndex)).lowerBound
        let invalid = json.replacingCharacters(in: rule..<ruleEnd, with: json[rule..<ruleEnd] + "," + json[rule..<ruleEnd])
        let store = PolicySnapshotStore()
        
        let outcome = ProviderPolicyLoader.load(ProviderPolicyDocument.saved(Data(invalid.utf8)), into: store)
        
        guard case .refused(.invalid) = outcome else {
            Issue.record("Expected a refused policy, got \(outcome)")
            return
        }
        #expect(store.current == nil)
        #expect(throws: (any Error).self) { try PolicySnapshot(compiling: duplicate) }
    }
    
    @Test
    func `A policy of a newer schema version than the provider reads publishes nothing`() throws {
        let json = try #require(String(data: SchemaCodec.encode(SecurityPolicy.denyingCurl(.enforce)), encoding: .utf8))
        let newer = json.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":2")
        try #require(newer != json)
        let store = PolicySnapshotStore()
        
        let outcome = ProviderPolicyLoader.load(ProviderPolicyDocument.saved(Data(newer.utf8)), into: store)
        
        #expect(outcome == .refused(.invalid(.invalid(.unsupportedVersion(2, supported: 1...1)))))
        #expect(store.current == nil)
    }
    
    @Test
    func `A refused policy denies every flow instead of switching enforcement off`() {
        let store = PolicySnapshotStore()
        
        ProviderPolicyLoader.load(ProviderPolicyDocument.saved(Data("not json".utf8)), into: store)
        
        #expect(store.decide(PolicyFlow()).appliedAction == .deny)
        #expect(store.decide(PolicyFlow(host: .known(FlowHost(normalizing: "www.example.test")))).appliedAction == .deny)
    }
    
    @Test
    func `A store that already holds a snapshot keeps it`() throws {
        let store = PolicySnapshotStore()
        try store.publish(SecurityPolicy.denyingCurl(.enforce, revision: 7))
        
        #expect(ProviderPolicyLoader.load(.absent, into: store) == .unchanged(.stale(activeRevision: 7, offeredRevision: 1)))
        let older = try SchemaCodec.encode(SecurityPolicy.denyingCurl(.audit, revision: 3))
        #expect(ProviderPolicyLoader.load(ProviderPolicyDocument.saved(older), into: store) == .unchanged(.stale(activeRevision: 7, offeredRevision: 3)))
        #expect(store.current?.revision == 7)
        #expect(store.current?.mode == .enforce)
    }
    
    @Test
    func `A log line holds no document content`() {
        let line = ProviderPolicyLoader.Outcome.refused(.invalid(.invalid(.outOfBounds))).logDescription
        
        #expect(line.contains("nothing published"))
        #expect(!line.contains("{"))
    }
    
    @Test
    func `An update publishes only a newer document into a running store`() throws {
        let store = PolicySnapshotStore()
        try store.publish(SecurityPolicy.denyingCurl(.enforce, revision: 4))
        
        #expect(try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.audit, revision: 5)), into: store)
            == .saved(identifier: "test-app-deny", revision: 5))
        #expect(try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 5)), into: store) == .unchanged)
        #expect(try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 3)), into: store)
            == .replayRefused(activeRevision: 5, offeredRevision: 3))
        #expect(store.current?.mode == .audit)
    }
    
    @Test
    func `An update that takes the policy away publishes nothing`() throws {
        let store = PolicySnapshotStore()
        try store.publish(SecurityPolicy.denyingCurl(.enforce, revision: 4))
        
        #expect(ProviderPolicyLoader.update(.absent, into: store) == .resetToBaseline)
        #expect(ProviderPolicyLoader.update(ProviderPolicyDocument.saved(7), into: store) == .refused(.notData))
        guard case .refused(.invalid) = ProviderPolicyLoader.update(ProviderPolicyDocument.saved(Data("{".utf8)), into: store) else {
            Issue.record("Expected a refused document")
            return
        }
        #expect(store.current?.revision == 4)
    }
    
    @Test
    func `An absent document on the active baseline is unchanged`() {
        let store = PolicySnapshotStore()
        ProviderPolicyLoader.load(.absent, into: store)
        
        #expect(ProviderPolicyLoader.update(.absent, into: store) == .unchanged)
        #expect(ProviderPolicyLoader.update(.absent, into: PolicySnapshotStore()) == .resetToBaseline)
    }
    
    // MARK: - First document over the baseline
    
    @Test
    func `A document of the baseline's own revision is enforced over the baseline, not read as a repeat`() throws {
        let store = PolicySnapshotStore()
        ProviderPolicyLoader.load(.absent, into: store)
        let document = try SchemaCodec.encode(SecurityPolicy.denyingCurl(.enforce, revision: 1))
        
        let outcome = ProviderPolicyLoader.update(ProviderPolicyDocument.saved(document), into: store)
        
        #expect(outcome == .saved(identifier: "test-app-deny", revision: 1))
        #expect(store.current?.identifier == "test-app-deny")
        #expect(!ProviderPolicyLoader.isBaseline(store.current))
    }
    
    @Test
    func `The same revision-one document again is then unchanged, and an older one cannot exist`() throws {
        let store = PolicySnapshotStore()
        ProviderPolicyLoader.load(.absent, into: store)
        let document = try SchemaCodec.encode(SecurityPolicy.denyingCurl(.enforce, revision: 1))
        ProviderPolicyLoader.update(ProviderPolicyDocument.saved(document), into: store)
        
        #expect(ProviderPolicyLoader.update(ProviderPolicyDocument.saved(document), into: store) == .unchanged)
        #expect(store.current?.identifier == "test-app-deny")
    }
    
    @Test
    func `Once a real policy is active the revision floor applies again`() throws {
        let store = PolicySnapshotStore()
        ProviderPolicyLoader.load(.absent, into: store)
        try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 1)), into: store)
        
        let other = SecurityPolicy(identifier: "other", revision: 1, mode: .enforce, defaultAction: .allow, rules: [])
        
        #expect(try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: other), into: store) == .unchanged)
        #expect(store.current?.identifier == "test-app-deny")
    }
    
    @Test
    func `A refused document over the baseline is refused and the caller replaces the store`() {
        let store = PolicySnapshotStore()
        ProviderPolicyLoader.load(.absent, into: store)
        
        guard case .refused(.invalid) = ProviderPolicyLoader.update(ProviderPolicyDocument.saved(Data("{".utf8)), into: store) else {
            Issue.record("Expected a refused document")
            return
        }
        #expect(ProviderPolicyLoader.isBaseline(store.current))
    }
    
    // MARK: - Upstream resolvers (ADR 0036 D1)
    
    @Test
    func `A load puts the resolvers of the saved policy into the current snapshot`() throws {
        let store = PolicySnapshotStore()
        
        let outcome = try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy([cloudflare, quad9])), into: store)
        
        #expect(outcome == .saved(identifier: "test-app-deny", revision: 2))
        #expect(store.current?.dnsResolvers == [cloudflare, quad9])
    }
    
    @Test
    func `A saved policy without resolvers and the baseline name none`() throws {
        let plain = PolicySnapshotStore()
        let baseline = PolicySnapshotStore()
        
        try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy(nil)), into: plain)
        ProviderPolicyLoader.load(.absent, into: baseline)
        
        #expect(plain.current?.dnsResolvers == nil)
        #expect(baseline.current?.dnsResolvers == nil)
    }
    
    @Test
    func `An update with a higher revision changes the resolver together with the revision`() throws {
        let store = PolicySnapshotStore()
        try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy([cloudflare], revision: 2)), into: store)
        
        let outcome = try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: resolverPolicy([quad9], revision: 3)), into: store)
        
        #expect(outcome == .saved(identifier: "test-app-deny", revision: 3))
        #expect(store.current?.dnsResolvers == [quad9])
        #expect(store.current?.revision == 3)
    }
    
    @Test
    func `An update can add and remove the resolvers`() throws {
        let store = PolicySnapshotStore()
        try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy(nil, revision: 2)), into: store)
        
        let added = try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: resolverPolicy([cloudflare], revision: 3)), into: store)
        #expect(added == .saved(identifier: "test-app-deny", revision: 3))
        #expect(store.current?.dnsResolvers == [cloudflare])
        
        let removed = try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: resolverPolicy(nil, revision: 4)), into: store)
        #expect(removed == .saved(identifier: "test-app-deny", revision: 4))
        #expect(store.current?.dnsResolvers == nil)
    }
    
    @Test
    func `The same revision with another resolver is unchanged and keeps the old resolver`() throws {
        let store = PolicySnapshotStore()
        try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy([cloudflare])), into: store)
        
        let outcome = try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: resolverPolicy([quad9])), into: store)
        
        #expect(outcome == .unchanged)
        #expect(store.current?.dnsResolvers == [cloudflare])
    }
    
    @Test
    func `A lower revision is refused as a replay and keeps the old resolver`() throws {
        let store = PolicySnapshotStore()
        try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy([cloudflare], revision: 5)), into: store)
        
        let outcome = try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: resolverPolicy([quad9], revision: 4)), into: store)
        
        #expect(outcome == .replayRefused(activeRevision: 5, offeredRevision: 4))
        #expect(store.current?.dnsResolvers == [cloudflare])
    }
    
    @Test
    func `A load that meets a store with a newer snapshot keeps its resolver`() throws {
        let store = PolicySnapshotStore()
        try store.publish(resolverPolicy([cloudflare], revision: 7))
        
        let outcome = try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy([quad9], revision: 3)), into: store)
        
        #expect(outcome == .unchanged(.stale(activeRevision: 7, offeredRevision: 3)))
        #expect(store.current?.dnsResolvers == [cloudflare])
    }
    
    @Test
    func `A snapshot taken before an update keeps its own resolver`() throws {
        let store = PolicySnapshotStore()
        try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy([cloudflare], revision: 2)), into: store)
        let before = try #require(store.current)
        
        let outcome = try ProviderPolicyLoader.update(ProviderPolicyDocument.saved(encoding: resolverPolicy([quad9], revision: 3)), into: store)
        
        #expect(outcome == .saved(identifier: "test-app-deny", revision: 3))
        #expect(before.dnsResolvers == [cloudflare])
        #expect(store.current?.dnsResolvers == [quad9])
    }
    
    @Test(arguments: [
        "{\"address\":\"resolver.example.com\",\"port\":53}",
        "{\"address\":\"0.0.0.0\",\"port\":53}",
        "{\"address\":\"1.1.1.1\",\"port\":0}",
        "{\"address\":\"::ffff:1.2.3.4\",\"port\":53}"
    ])
    func `An update with a refused resolver is refused whole, whatever its revision`(entry: String) throws {
        let store = PolicySnapshotStore()
        try ProviderPolicyLoader.load(ProviderPolicyDocument.saved(encoding: resolverPolicy([cloudflare], revision: 2)), into: store)
        let json = try #require(String(data: SchemaCodec.encode(resolverPolicy([cloudflare], revision: 9)), encoding: .utf8))
        let tampered = json.replacingOccurrences(of: "{\"address\":\"1.1.1.1\",\"port\":53}", with: entry)
        try #require(tampered != json)
        
        let outcome = ProviderPolicyLoader.update(ProviderPolicyDocument.saved(Data(tampered.utf8)), into: store)
        
        guard case .refused(.invalid(.invalid)) = outcome else {
            Issue.record("Expected a refused document, got \(outcome)")
            return
        }
        // A store keeps its snapshot; the caller replaces it with an empty one, which denies every flow.
        #expect(store.current?.dnsResolvers == [cloudflare])
        #expect(store.current?.revision == 2)
    }
    
    @Test
    func `A load with a refused resolver publishes nothing, so no resolver and no allow path`() throws {
        let store = PolicySnapshotStore()
        let json = try #require(String(data: SchemaCodec.encode(resolverPolicy([cloudflare])), encoding: .utf8))
        let tampered = json.replacingOccurrences(of: "\"dnsResolvers\":[{\"address\":\"1.1.1.1\",\"port\":53}]", with: "\"dnsResolvers\":[]")
        try #require(tampered != json)
        
        let outcome = ProviderPolicyLoader.load(ProviderPolicyDocument.saved(Data(tampered.utf8)), into: store)
        
        #expect(outcome == .refused(.invalid(.invalid(.invalid(SchemaViolation(path: "$.body.dnsResolvers", reason: .missingRequired))))))
        #expect(store.current == nil)
        #expect(store.decide(PolicyFlow()).appliedAction == .deny)
    }
}
