//
//  DNSProxyPolicyClientTests.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisFilter
import WardAxisPolicy
@testable import WardAxis

private let sampleDocument = Data("document".utf8)

@Suite("DNS proxy policy error")
struct DNSProxyPolicyErrorTests {
    @Test
    func `Every error has a fixed log name that holds no detail`() {
        let errors: [DNSProxyPolicyError] = [
            .unsupportedPlatform, .invalidConfiguration, .documentTooLarge, .notRunning, .peerRejected, .timedOut, .invalidReply
        ]
        
        let names = errors.map(\.logName)
        
        #expect(Set(names).count == errors.count)
        #expect(names == ["unsupportedPlatform", "invalidConfiguration", "documentTooLarge", "notRunning", "peerRejected", "timedOut", "invalidReply"])
    }
}

@Suite("DNS proxy policy client")
struct DNSProxyPolicyClientTests {
    @Test
    func `A document over the schema bound is refused before anything is resolved or dialled`() async {
        // A bundle that would fail as an invalid configuration, so the size check is proven to come first.
        let client = DNSProxyPolicyClient(bundle: TestBundle.unitTests, timeout: .milliseconds(50))
        
        await #expect(throws: DNSProxyPolicyError.documentTooLarge) {
            _ = try await client.apply(Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1))
        }
    }

#if os(macOS)
    @Test
    func `A bundle that names no DNS proxy extension fails as an invalid configuration`() async {
        let client = DNSProxyPolicyClient(bundle: TestBundle.unitTests, timeout: .milliseconds(50))
        
        await #expect(throws: DNSProxyPolicyError.invalidConfiguration) {
            _ = try await client.apply(sampleDocument)
        }
    }
    
    @Test
    func `No document and a document at the size bound both reach validation, not the size refusal`() async {
        let client = DNSProxyPolicyClient(bundle: TestBundle.unitTests, timeout: .milliseconds(50))
        
        await #expect(throws: DNSProxyPolicyError.invalidConfiguration) {
            _ = try await client.apply(nil)
        }
        await #expect(throws: DNSProxyPolicyError.invalidConfiguration) {
            _ = try await client.apply(Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize))
        }
    }
    
    @Test
    func `A host that names only the NetworkFilter extension never dials the DNS proxy`() async throws {
        let host = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.agnidia.wardaxis",
            SystemExtensionComponent.networkFilter.infoPlistKey: "com.agnidia.wardaxis.networkfilter"
        ])
        let client = DNSProxyPolicyClient(bundle: host.bundle, timeout: .milliseconds(50))
        
        await #expect(throws: DNSProxyPolicyError.invalidConfiguration) {
            _ = try await client.apply(sampleDocument)
        }
    }
    
    @Test(arguments: [
        "com.evil.dnsproxy",
        "com.agnidia.wardaxis.dns.proxy",
        "com.agnidia.wardaxisevil.dnsproxy",
        "",
        "$(DNS_PROXY_BUNDLE_ID)"
    ])
    func `A DNS proxy ID that is not a direct child of the host is refused`(extensionID: String) async throws {
        let host = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.agnidia.wardaxis",
            SystemExtensionComponent.dnsProxy.infoPlistKey: extensionID
        ])
        let client = DNSProxyPolicyClient(bundle: host.bundle, timeout: .milliseconds(50))
        
        await #expect(throws: DNSProxyPolicyError.invalidConfiguration) {
            _ = try await client.apply(sampleDocument)
        }
    }
    
    @Test
    func `A valid bundle with no listener fails closed, never as success`() async throws {
        let host = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.agnidia.policytest",
            SystemExtensionComponent.dnsProxy.infoPlistKey: "com.agnidia.policytest.dnsproxy"
        ])
        let client = DNSProxyPolicyClient(bundle: host.bundle, timeout: .milliseconds(500))
        
        // An unsigned or ad hoc test host has no team, so the call stops at validation. A host
        // signed by a team dials a service nobody registered, which reads as not running.
        let expected: DNSProxyPolicyError = ProviderChannel.ownTeamIdentifier() == nil ? .invalidConfiguration : .notRunning
        do {
            _ = try await client.apply(sampleDocument)
            Issue.record("A policy with no listener must not succeed")
        } catch {
            #expect(error == expected)
        }
    }
#else
    @Test
    func `Off macOS every call fails as unsupported`() async {
        let client = DNSProxyPolicyClient(bundle: TestBundle.unitTests)
        
        await #expect(throws: DNSProxyPolicyError.unsupportedPlatform) {
            _ = try await client.apply(sampleDocument)
        }
    }
#endif

    @Test
    func `The call is bound to two seconds`() {
        #expect(DNSProxyPolicyClient.defaultTimeout == .seconds(2))
    }
    
    @Test
    func `Every outcome the provider can send is known to the app, and no other code is`() {
        for outcome in DNSPolicyApplyOutcome.allCases {
            #expect(DNSPolicyApplyOutcome(rawValue: outcome.rawValue) == outcome)
        }
        #expect(DNSPolicyApplyOutcome(rawValue: 0) == nil)
        #expect(DNSPolicyApplyOutcome(rawValue: DNSPolicyApplyOutcome.allCases.count + 1) == nil)
        #expect(DNSPolicyApplyOutcome(rawValue: -1) == nil)
    }
}

#if DEBUG
@Suite("Mock DNS proxy policy client")
struct MockDNSProxyPolicyClientTests {
    @Test
    func `The mock records each document as the wire carries it and answers applied by default`() async throws {
        let mock = MockDNSProxyPolicyClient()
        
        let first = try await mock.apply(sampleDocument)
        let second = try await mock.apply(nil)
        
        #expect(first == .applied)
        #expect(second == .applied)
        #expect(mock.documents == [sampleDocument, Data()])
        #expect(mock.requestCount == 2)
    }
    
    @Test(arguments: DNSPolicyApplyOutcome.allCases)
    func `The mock answers its scripted outcome`(outcome: DNSPolicyApplyOutcome) async throws {
        let mock = MockDNSProxyPolicyClient(outcome: outcome)
        
        #expect(try await mock.apply(sampleDocument) == outcome)
    }
    
    @Test(arguments: [
        DNSProxyPolicyError.unsupportedPlatform, .invalidConfiguration, .documentTooLarge, .notRunning, .peerRejected, .timedOut, .invalidReply
    ])
    func `The mock throws its scripted error and still records the document`(error: DNSProxyPolicyError) async {
        let mock = MockDNSProxyPolicyClient(error: error)
        
        await #expect(throws: error) {
            _ = try await mock.apply(sampleDocument)
        }
        
        #expect(mock.documents == [sampleDocument])
    }
    
    @Test
    func `Clearing the scripted error makes later requests succeed`() async throws {
        let mock = MockDNSProxyPolicyClient(error: .notRunning)
        await #expect(throws: DNSProxyPolicyError.notRunning) { _ = try await mock.apply(sampleDocument) }
        
        mock.setError(nil)
        _ = try await mock.apply(sampleDocument)
        
        #expect(mock.requestCount == 2)
    }
}
#endif
