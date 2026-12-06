//
//  ProviderPolicyDocumentTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxisPolicy

/// TB4: the saved configuration is an untyped dictionary. One reader turns it into a typed
/// value, so no provider decides on a dictionary and no value is coerced into `Data`.
@Suite("Provider policy document")
struct ProviderPolicyDocumentTests {
    @Test
    func `A configuration without the policy key reads as absent`() {
        for configuration in [nil, [:], ["other": Data([1])], ["Policy": Data([1])]] as [[String: Any]?] {
            #expect(ProviderPolicyDocument(providerConfiguration: configuration) == .absent)
        }
    }
    
    @Test
    func `A Data value reads as the document, byte for byte`() {
        let bytes = Data([0x7B, 0x7D, 0x00])
        let document = ProviderPolicyDocument(providerConfiguration: [ProviderPolicyConfiguration.policyKey: bytes])
        
        #expect(document == .document(bytes))
        #expect(document.data == bytes)
    }
    
    @Test
    func `An empty Data value is a document, not absent`() {
        let document = ProviderPolicyDocument(providerConfiguration: [ProviderPolicyConfiguration.policyKey: Data()])
        
        #expect(document == .document(Data()))
    }
    
    @Test(arguments: ["a string", 42, 4.5, true, ["nested": true], [1, 2], NSNull()] as [any Sendable])
    func `A value that is not Data reads as notData and is never coerced`(value: any Sendable) {
        let document = ProviderPolicyDocument(providerConfiguration: [ProviderPolicyConfiguration.policyKey: value])
        
        #expect(document == .notData)
        #expect(document.data == nil)
    }
    
    @Test
    func `Only absent and notData have no bytes`() {
        #expect(ProviderPolicyDocument.absent.data == nil)
        #expect(ProviderPolicyDocument.notData.data == nil)
    }
    
    // MARK: - Writer
    
    @Test
    func `The writer saves no dictionary for no document`() {
        #expect(ProviderPolicyConfiguration.dictionary(for: nil) == nil)
    }
    
    @Test
    func `The writer saves the document under the policy key and nothing else`() {
        let bytes = Data([1, 2, 3])
        let saved = ProviderPolicyConfiguration.dictionary(for: bytes)
        
        #expect(saved?.count == 1)
        #expect(saved?[ProviderPolicyConfiguration.policyKey] as? Data == bytes)
    }
    
    @Test(arguments: [Data(), Data([0]), Data(repeating: 0x20, count: 4096)])
    func `What the writer saves, the reader reads back`(bytes: Data) {
        let saved = ProviderPolicyConfiguration.dictionary(for: bytes)
        
        #expect(ProviderPolicyDocument(providerConfiguration: saved) == .document(bytes))
        #expect(ProviderPolicyDocument(providerConfiguration: ProviderPolicyConfiguration.dictionary(for: nil)) == .absent)
    }
}
