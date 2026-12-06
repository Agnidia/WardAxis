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

private let denyCurl = PolicyRule(
    identifier: "deny-curl",
    priority: 100,
    enabled: true,
    audit: false,
    action: .deny,
    match: PolicyMatch(application: ApplicationMatcher(signingIdentifier: "com.apple.curl", teamIdentifier: nil, isPlatformBinary: true))
)

private func curlPolicy(_ mode: PolicyMode, revision: Int64 = 2) -> SecurityPolicy {
    SecurityPolicy(identifier: "test-app-deny", revision: revision, mode: mode, defaultAction: .allow, rules: [denyCurl])
}

private func saved(_ value: Any) -> ProviderPolicyDocument {
    ProviderPolicyDocument(providerConfiguration: [ProviderPolicyConfiguration.policyKey: value])
}

private func saved(encoding policy: SecurityPolicy) throws -> ProviderPolicyDocument {
    try saved(SchemaCodec.encode(policy))
}

/// One byte over the bound that `SchemaCodec` reads.
private let oversizeDocument = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1)

@Suite("Provider policy loader")
struct ProviderPolicyLoaderTests {
    @Test
    func `A valid saved policy is published`() throws {
        let store = PolicySnapshotStore()
        let document = try SchemaCodec.encode(curlPolicy(.enforce))
        
        let outcome = ProviderPolicyLoader.load(saved(document), into: store)
        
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
        
        #expect(ProviderPolicyLoader.load(saved(value), into: store) == .refused(.notData))
        #expect(store.current == nil)
    }
    
    @Test
    func `Malformed and oversize documents publish nothing`() {
        let documents = [
            Data(),
            Data("not json".utf8),
            Data("{\"schema\":\"securityPolicy\"}".utf8),
            oversizeDocument
        ]
        for document in documents {
            let store = PolicySnapshotStore()
            let outcome = ProviderPolicyLoader.load(saved(document), into: store)
            
            guard case .refused(.invalid) = outcome else {
                Issue.record("Expected a refused document, got \(outcome)")
                continue
            }
            #expect(store.current == nil)
        }
    }
    
    @Test
    func `An invalid policy publishes nothing, never enforcing it`() throws {
        let duplicate = SecurityPolicy(identifier: "dup", revision: 5, mode: .enforce, defaultAction: .deny, rules: [denyCurl, denyCurl])
        let document = try SchemaCodec.encode(curlPolicy(.enforce))
        // Encoding refuses an invalid policy, so the duplicate is spliced into a valid document.
        let json = try #require(String(data: document, encoding: .utf8))
        let rule = try #require(json.range(of: "\"rules\":[")).upperBound
        let ruleEnd = try #require(json.range(of: "]}", range: rule..<json.endIndex)).lowerBound
        let invalid = json.replacingCharacters(in: rule..<ruleEnd, with: json[rule..<ruleEnd] + "," + json[rule..<ruleEnd])
        let store = PolicySnapshotStore()
        
        let outcome = ProviderPolicyLoader.load(saved(Data(invalid.utf8)), into: store)
        
        guard case .refused(.invalid) = outcome else {
            Issue.record("Expected a refused policy, got \(outcome)")
            return
        }
        #expect(store.current == nil)
        #expect(throws: (any Error).self) { try PolicySnapshot(compiling: duplicate) }
    }
    
    @Test
    func `A policy of a newer schema version than the provider reads publishes nothing`() throws {
        let json = try #require(String(data: SchemaCodec.encode(curlPolicy(.enforce)), encoding: .utf8))
        let newer = json.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":2")
        try #require(newer != json)
        let store = PolicySnapshotStore()
        
        let outcome = ProviderPolicyLoader.load(saved(Data(newer.utf8)), into: store)
        
        #expect(outcome == .refused(.invalid(.invalid(.unsupportedVersion(2, supported: 1...1)))))
        #expect(store.current == nil)
    }
    
    @Test
    func `A refused policy denies every flow instead of switching enforcement off`() {
        let store = PolicySnapshotStore()
        
        ProviderPolicyLoader.load(saved(Data("not json".utf8)), into: store)
        
        #expect(store.decide(PolicyFlow()).appliedAction == .deny)
        #expect(store.decide(PolicyFlow(host: .known(FlowHost(normalizing: "www.example.test")))).appliedAction == .deny)
    }
    
    @Test
    func `A store that already holds a snapshot keeps it`() throws {
        let store = PolicySnapshotStore()
        try store.publish(curlPolicy(.enforce, revision: 7))
        
        #expect(ProviderPolicyLoader.load(.absent, into: store) == .unchanged(.stale(activeRevision: 7, offeredRevision: 1)))
        let older = try SchemaCodec.encode(curlPolicy(.audit, revision: 3))
        #expect(ProviderPolicyLoader.load(saved(older), into: store) == .unchanged(.stale(activeRevision: 7, offeredRevision: 3)))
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
        try store.publish(curlPolicy(.enforce, revision: 4))
        
        #expect(try ProviderPolicyLoader.update(saved(encoding: curlPolicy(.audit, revision: 5)), into: store)
            == .saved(identifier: "test-app-deny", revision: 5))
        #expect(try ProviderPolicyLoader.update(saved(encoding: curlPolicy(.enforce, revision: 5)), into: store) == .unchanged)
        #expect(try ProviderPolicyLoader.update(saved(encoding: curlPolicy(.enforce, revision: 3)), into: store)
            == .replayRefused(activeRevision: 5, offeredRevision: 3))
        #expect(store.current?.mode == .audit)
    }
    
    @Test
    func `An update that takes the policy away publishes nothing`() throws {
        let store = PolicySnapshotStore()
        try store.publish(curlPolicy(.enforce, revision: 4))
        
        #expect(ProviderPolicyLoader.update(.absent, into: store) == .resetToBaseline)
        #expect(ProviderPolicyLoader.update(saved(7), into: store) == .refused(.notData))
        guard case .refused(.invalid) = ProviderPolicyLoader.update(saved(Data("{".utf8)), into: store) else {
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
}
