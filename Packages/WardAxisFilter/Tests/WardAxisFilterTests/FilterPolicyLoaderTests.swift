//
//  FilterPolicyLoaderTests.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisFilter
import WardAxisPolicy

@Suite("Filter policy loader")
struct FilterPolicyLoaderTests {
    @Test
    func `A valid vendor policy is published`() throws {
        let store = PolicySnapshotStore()
        let document = try SchemaCodec.encode(curlPolicy(.enforce))
        
        let outcome = FilterPolicyLoader.load(vendorConfiguration: vendor(document), into: store)
        
        #expect(outcome == .vendor(identifier: "test-app-deny", revision: 2))
        #expect(store.current?.mode == .enforce)
    }
    
    @Test
    func `The baseline is an audit policy that allows, at the lowest revision`() throws {
        let snapshot = try PolicySnapshot(compiling: FilterPolicyLoader.baseline)
        
        #expect(snapshot.mode == .audit)
        #expect(snapshot.defaultAction == .allow)
        #expect(snapshot.revision == 1)
    }
    
    @Test
    func `No configuration or no policy key starts on the baseline`() {
        for configuration in [nil, [:], ["other": Data()]] as [[String: Any]?] {
            let store = PolicySnapshotStore()
            
            #expect(FilterPolicyLoader.load(vendorConfiguration: configuration, into: store) == .baseline)
            #expect(store.current?.identifier == FilterPolicyLoader.baseline.identifier)
        }
    }
    
    @Test(arguments: ["a string", 42, ["nested": true]] as [any Sendable])
    func `A policy value that is not data publishes nothing`(value: any Sendable) {
        let store = PolicySnapshotStore()
        
        #expect(FilterPolicyLoader.load(vendorConfiguration: vendor(value), into: store) == .refused(.notData))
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
            let outcome = FilterPolicyLoader.load(vendorConfiguration: vendor(document), into: store)
            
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
        
        let outcome = FilterPolicyLoader.load(vendorConfiguration: vendor(Data(invalid.utf8)), into: store)
        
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
        
        let outcome = FilterPolicyLoader.load(vendorConfiguration: vendor(Data(newer.utf8)), into: store)
        
        #expect(outcome == .refused(.invalid(.invalid(.unsupportedVersion(2, supported: 1...1)))))
        #expect(store.current == nil)
    }
    
    @Test
    func `A refused policy denies every flow instead of switching enforcement off`() {
        let decider = decider()
        
        FilterPolicyLoader.load(vendorConfiguration: vendor(Data("not json".utf8)), into: decider.store)
        
        #expect(decider.decide(observation(token: safariToken)).appliedAction == .deny)
        #expect(decider.decide(observation(token: curlToken)).appliedAction == .deny)
    }
    
    @Test
    func `A store that already holds a snapshot keeps it`() throws {
        let store = PolicySnapshotStore()
        try store.publish(curlPolicy(.enforce, revision: 7))
        
        #expect(FilterPolicyLoader.load(vendorConfiguration: nil, into: store) == .unchanged(.stale(activeRevision: 7, offeredRevision: 1)))
        let older = try SchemaCodec.encode(curlPolicy(.audit, revision: 3))
        #expect(FilterPolicyLoader.load(vendorConfiguration: vendor(older), into: store) == .unchanged(.stale(activeRevision: 7, offeredRevision: 3)))
        #expect(store.current?.revision == 7)
        #expect(store.current?.mode == .enforce)
    }
    
    @Test
    func `A log line holds no document content`() {
        let line = FilterPolicyLoader.Outcome.refused(.invalid(.invalid(.outOfBounds))).logDescription
        
        #expect(line.contains("nothing published"))
        #expect(!line.contains("{"))
    }
    
    @Test
    func `An update publishes only a newer document into a running store`() throws {
        let store = PolicySnapshotStore()
        try store.publish(curlPolicy(.enforce, revision: 4))
        
        #expect(try FilterPolicyLoader.update(vendorConfiguration: vendor(encoding: curlPolicy(.audit, revision: 5)), into: store)
            == .vendor(identifier: "test-app-deny", revision: 5))
        #expect(try FilterPolicyLoader.update(vendorConfiguration: vendor(encoding: curlPolicy(.enforce, revision: 5)), into: store) == .unchanged)
        #expect(try FilterPolicyLoader.update(vendorConfiguration: vendor(encoding: curlPolicy(.enforce, revision: 3)), into: store)
            == .replayRefused(activeRevision: 5, offeredRevision: 3))
        #expect(store.current?.mode == .audit)
    }
    
    @Test
    func `An update that takes the policy away publishes nothing`() throws {
        let store = PolicySnapshotStore()
        try store.publish(curlPolicy(.enforce, revision: 4))
        
        #expect(FilterPolicyLoader.update(vendorConfiguration: nil, into: store) == .resetToBaseline)
        #expect(FilterPolicyLoader.update(vendorConfiguration: vendor(7), into: store) == .refused(.notData))
        guard case .refused(.invalid) = FilterPolicyLoader.update(vendorConfiguration: vendor(Data("{".utf8)), into: store) else {
            Issue.record("Expected a refused document")
            return
        }
        #expect(store.current?.revision == 4)
    }
    
    @Test
    func `An absent document on the active baseline is unchanged`() {
        let store = PolicySnapshotStore()
        FilterPolicyLoader.load(vendorConfiguration: nil, into: store)
        
        #expect(FilterPolicyLoader.update(vendorConfiguration: nil, into: store) == .unchanged)
        #expect(FilterPolicyLoader.update(vendorConfiguration: nil, into: PolicySnapshotStore()) == .resetToBaseline)
    }
}
