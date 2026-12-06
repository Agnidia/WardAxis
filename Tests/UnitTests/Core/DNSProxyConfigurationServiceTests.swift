//
//  DNSProxyConfigurationServiceTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxis
#if os(macOS)
import NetworkExtension
#endif

@Suite("DNS proxy configuration service")
struct DNSProxyConfigurationServiceTests {
    private static let ownID = MockDNSProxyConfigurationService.providerIdentifier
    
    // MARK: - Classification
    
    @Test
    func `No saved configuration reads as not configured`() {
        #expect(DNSProxyConfigurationService.state(of: nil, ownProviderIdentifier: Self.ownID) == .notConfigured)
    }
    
    @Test(arguments: [true, false])
    func `A configuration naming the app's own provider is the app's`(isEnabled: Bool) {
        let configuration = DNSProxyConfiguration(providerBundleIdentifier: Self.ownID, isEnabled: isEnabled)
        
        #expect(DNSProxyConfigurationService.state(of: configuration, ownProviderIdentifier: Self.ownID) == .saved(configuration))
    }
    
    @Test(arguments: [
        "",
        "com.example.host.dnsproxyx",
        "com.example.host.networkfilter",
        "COM.EXAMPLE.HOST.DNSPROXY",
        "com.example.host.dnsproxy ",
        " com.example.host.dnsproxy",
        "com.example.host.dnsproxy\u{0}",
        "com.example.host",
        "com.evil.dnsproxy"
    ])
    func `Any other provider is foreign, even when enabled`(provider: String) {
        let configuration = DNSProxyConfiguration(providerBundleIdentifier: provider, isEnabled: true)
        
        #expect(DNSProxyConfigurationService.state(of: configuration, ownProviderIdentifier: Self.ownID) == .foreign)
    }
    
    @Test
    func `The NetworkFilter provider is foreign to the DNS proxy`() {
        let configuration = DNSProxyConfiguration(
            providerBundleIdentifier: MockFilterConfigurationService.providerIdentifier,
            isEnabled: false
        )
        
        #expect(DNSProxyConfigurationService.state(of: configuration, ownProviderIdentifier: Self.ownID) == .foreign)
    }
    
    @Test
    func `The saved configuration keeps exactly the provider and the flag`() {
        let configuration = DNSProxyConfiguration(providerBundleIdentifier: Self.ownID, isEnabled: true)
        
        #expect(configuration.providerBundleIdentifier == Self.ownID)
        #expect(configuration.isEnabled)
        #expect(configuration != DNSProxyConfiguration(providerBundleIdentifier: Self.ownID, isEnabled: false))
    }
    
    // MARK: - Policy document
    
    private static let document = Data("policy".utf8)
    
    private static func configuration(isEnabled: Bool = true, document: Data? = nil) -> DNSProxyConfiguration {
        DNSProxyConfiguration(providerBundleIdentifier: ownID, isEnabled: isEnabled, policyDocument: document)
    }
    
    @Test
    func `With no policy the provider gets no provider configuration`() {
        #expect(ProviderPolicyConfiguration.dictionary(for: nil) == nil)
        #expect(Self.configuration().policyDocument == nil)
    }
    
    @Test
    func `A policy document is saved under the key the provider reads, and nothing else`() throws {
        let provider = try #require(ProviderPolicyConfiguration.dictionary(for: Self.document))
        
        #expect(provider.count == 1)
        #expect(ProviderPolicyConfiguration.policyKey == "policy")
        #expect(provider[ProviderPolicyConfiguration.policyKey] as? Data == Self.document)
    }
    
    @Test
    func `An empty document is saved as it is, so the provider refuses it instead of reading none`() throws {
        let provider = try #require(ProviderPolicyConfiguration.dictionary(for: Data()))
        
        #expect(provider[ProviderPolicyConfiguration.policyKey] as? Data == Data())
    }
    
    @Test
    func `A saved configuration with another document is another configuration`() {
        #expect(Self.configuration(document: Self.document) != Self.configuration())
        #expect(Self.configuration(document: Self.document) == Self.configuration(document: Self.document))
        #expect(Self.configuration(document: Self.document) != Self.configuration(document: Data("other".utf8)))
    }
    
    @Test
    func `A changed policy is saved only into the app's own enabled configuration`() {
        let enabled = Self.configuration(document: Data("old".utf8))
        
        let update = DNSProxyConfigurationService.policyUpdate(of: .saved(enabled), policyDocument: Self.document)
        
        #expect(update == Self.configuration(document: Self.document))
        #expect(update?.isEnabled == true)
        #expect(update?.providerBundleIdentifier == Self.ownID)
    }
    
    @Test
    func `A policy added to an enabled proxy that had none is saved`() {
        let update = DNSProxyConfigurationService.policyUpdate(of: .saved(Self.configuration()), policyDocument: Self.document)
        
        #expect(update == Self.configuration(document: Self.document))
    }
    
    @Test
    func `Removing the document is a change too, so the provider returns to its baseline`() {
        let enabled = Self.configuration(document: Self.document)
        
        let update = DNSProxyConfigurationService.policyUpdate(of: .saved(enabled), policyDocument: nil)
        
        #expect(update == Self.configuration())
        #expect(update?.policyDocument == nil)
    }
    
    @Test
    func `No policy save for a current, disabled, foreign or missing configuration`() {
        let states: [DNSProxyConfigurationState] = [
            .saved(Self.configuration(document: Self.document)),
            .saved(Self.configuration(isEnabled: false)),
            .saved(Self.configuration(isEnabled: false, document: Data("old".utf8))),
            .foreign,
            .notConfigured
        ]
        for state in states {
            #expect(DNSProxyConfigurationService.policyUpdate(of: state, policyDocument: Self.document) == nil)
        }
    }
    
    @Test
    func `A disabled configuration is never enabled by a policy save, even with no document`() {
        #expect(DNSProxyConfigurationService.policyUpdate(of: .saved(Self.configuration(isEnabled: false, document: Self.document)), policyDocument: nil) == nil)
    }
    
    @Test
    func `The demo policy blocks its host for a known application and is read by the provider loader`() throws {
        let document = try #require(DemoFilterPolicy.document(arguments: ["WardAxis", DemoFilterPolicy.launchArgument]))
        let provider = try #require(ProviderPolicyConfiguration.dictionary(for: document))
        let store = PolicySnapshotStore()
        let browser = FlowApplication(ApplicationIdentity(
            signingIdentifier: "com.apple.Safari",
            teamIdentifier: nil,
            isPlatformBinary: true,
            bundleIdentifier: "com.apple.Safari"
        ))
        func lookup(_ name: [String]) -> PolicyFlow {
            PolicyFlow(
                application: browser,
                host: FlowHost.observed(dnsLabels: name.map { Array($0.utf8) }),
                address: .known(nil),
                transport: .known(nil),
                port: .known(nil)
            )
        }
        
        #expect(ProviderPolicyLoader.load(ProviderPolicyDocument(providerConfiguration: provider), into: store) == .saved(identifier: "demo-deny-curl", revision: 3))
        
        let blocked = store.decide(lookup(["blocked", "wardaxis", "test"]))
        #expect(blocked.appliedAction == .deny)
        #expect(blocked.decision.ruleIdentifier == "deny-blocked-host")
        #expect(store.decide(lookup(["BLOCKED", "WardAxis", "TEST"])).appliedAction == .deny)
        #expect(store.decide(lookup(["example", "com"])).appliedAction == .allow)
        #expect(store.decide(lookup(["_dmarc", "blocked", "wardaxis", "test"])).appliedAction == .allow)
    }
    
    @Test
    func `The demo policy revision replaces the baseline and the document an earlier build saved`() {
        #expect(DemoFilterPolicy.policy.revision > 2)
        #expect(DemoFilterPolicy.blockedHost == "blocked.wardaxis.test")
        #expect(DemoFilterPolicy.policy.rules.contains { $0.match.destinationHosts == [DemoFilterPolicy.blockedHost] && $0.action == .deny })
    }
    
    // MARK: - Mock
    
    @Test @MainActor
    func `The mock saves a changed policy into an enabled proxy and records it`() async throws {
        let mock = MockDNSProxyConfigurationService(stored: .saved(Self.configuration()))
        mock.policyDocument = Self.document
        
        let state = try await mock.savePolicy()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(mock.savedPolicies == [Self.document])
        #expect(mock.savedValues.isEmpty)
        
        _ = try await mock.savePolicy()
        
        #expect(mock.savedPolicies == [Self.document])
    }
    
    @Test @MainActor
    func `The mock saves no policy into a disabled, foreign or missing configuration`() async throws {
        for stored in [DNSProxyConfigurationState.saved(Self.configuration(isEnabled: false)), .foreign, .notConfigured] {
            let mock = MockDNSProxyConfigurationService(stored: stored)
            mock.policyDocument = Self.document
            
            let state = try await mock.savePolicy()
            
            #expect(state == stored)
            #expect(mock.savedPolicies.isEmpty)
        }
    }
    
    @Test @MainActor
    func `The mock refuses a policy save with its save error`() async {
        let mock = MockDNSProxyConfigurationService(stored: .saved(Self.configuration()))
        mock.policyDocument = Self.document
        mock.saveError = .configurationStale
        
        await #expect(throws: DNSProxyConfigurationError.configurationStale) {
            _ = try await mock.savePolicy()
        }
        
        #expect(mock.savedPolicies.isEmpty)
        #expect(mock.stored == .saved(Self.configuration()))
    }
    
    @Test @MainActor
    func `A configuration the mock saves holds the policy document`() async throws {
        let mock = MockDNSProxyConfigurationService()
        mock.policyDocument = Self.document
        
        let state = try await mock.setEnabled(true)
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
    }
    
    // MARK: - Errors
    
    @Test(arguments: [
        (DNSProxyConfigurationError.unsupportedPlatform, "unsupportedPlatform"),
        (.invalidIdentifier, "invalidIdentifier"),
        (.foreignConfiguration, "foreignConfiguration"),
        (.configurationInvalid, "configurationInvalid"),
        (.configurationDisabled, "configurationDisabled"),
        (.configurationStale, "configurationStale"),
        (.configurationCannotBeRemoved, "configurationCannotBeRemoved"),
        (.unknown(code: 4242), "unknown")
    ])
    func `A logged error is a fixed name per case, never an OS code`(error: DNSProxyConfigurationError, name: String) {
        #expect(error.logName == name)
        #expect(!error.logName.contains("4242"))
    }
    
    @Test
    func `Two unknown codes log the same name`() {
        #expect(DNSProxyConfigurationError.unknown(code: 1).logName == DNSProxyConfigurationError.unknown(code: 2).logName)
    }
    
    // MARK: - Refusal
    
    @Test @MainActor
    func `An invalid identifier refuses every call`() async {
        let service = DNSProxyConfigurationService(bundle: Bundle(for: BundleMarker.self))

#if os(macOS)
        let expected = DNSProxyConfigurationError.invalidIdentifier
#else
        let expected = DNSProxyConfigurationError.unsupportedPlatform
#endif
        await #expect(throws: expected) {
            _ = try await service.setEnabled(true)
        }
        await #expect(throws: expected) {
            _ = try await service.setEnabled(false)
        }
        await #expect(throws: expected) {
            _ = try await service.load()
        }
        await #expect(throws: expected) {
            _ = try await service.savePolicy()
        }
        await #expect(throws: expected) {
            try await service.remove()
        }
    }
    
    @Test @MainActor
    func `A host that names only the NetworkFilter extension never saves a DNS proxy configuration`() async throws {
        let host = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.agnidia.wardaxis",
            SystemExtensionComponent.networkFilter.infoPlistKey: "com.agnidia.wardaxis.networkfilter"
        ])
        let service = DNSProxyConfigurationService(bundle: host.bundle)

#if os(macOS)
        let expected = DNSProxyConfigurationError.invalidIdentifier
#else
        let expected = DNSProxyConfigurationError.unsupportedPlatform
#endif
        await #expect(throws: expected) {
            _ = try await service.setEnabled(true)
        }
        await #expect(throws: expected) {
            _ = try await service.load()
        }
        await #expect(throws: expected) {
            try await service.remove()
        }
    }

#if os(macOS)

    // MARK: - OS error mapping
    
    @Test(arguments: [
        (NEDNSProxyManagerError.configurationInvalid, DNSProxyConfigurationError.configurationInvalid),
        (.configurationDisabled, .configurationDisabled),
        (.configurationStale, .configurationStale),
        (.configurationCannotBeRemoved, .configurationCannotBeRemoved)
    ])
    func `Each OS error code maps to its case`(code: NEDNSProxyManagerError, expected: DNSProxyConfigurationError) {
        let error = NSError(domain: NEDNSProxyErrorDomain, code: code.rawValue)
        
        #expect(DNSProxyConfigurationService.map(error) == expected)
    }
    
    @Test(arguments: [0, 9999, -1, Int.max])
    func `An out-of-range OS code maps to unknown`(code: Int) {
        #expect(DNSProxyConfigurationService.map(NSError(domain: NEDNSProxyErrorDomain, code: code)) == .unknown(code: code))
    }
    
    @Test
    func `An error from another domain never maps to a known case`() {
        let code = NEDNSProxyManagerError.configurationStale.rawValue
        
        #expect(DNSProxyConfigurationService.map(NSError(domain: NSCocoaErrorDomain, code: code)) == .unknown(code: code))
    }
    
    @Test
    func `A NetworkFilter error never maps to a DNS proxy case`() {
        let code = NEFilterManagerError.configurationStale.rawValue
        
        #expect(DNSProxyConfigurationService.map(NSError(domain: NEFilterErrorDomain, code: code)) == .unknown(code: code))
    }
    
    @Test
    func `A Swift error that is not an NSError maps to unknown`() {
        struct Other: Error {}
        
        guard case .unknown = DNSProxyConfigurationService.map(Other()) else {
            Issue.record("a foreign error was mapped to a known case")
            return
        }
    }
#endif
}

/// The test bundle carries no DNSProxy identifier, so the service must refuse it.
private final class BundleMarker {}
