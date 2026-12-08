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
        let service = DNSProxyConfigurationService(bundle: Bundle(for: BundleMarker.self), policyClient: MockDNSProxyPolicyClient(), preferences: MockDNSProxyPreferences())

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
    func `A refused policy save sends nothing`() async {
        let client = MockDNSProxyPolicyClient()
        let service = DNSProxyConfigurationService(bundle: Bundle(for: BundleMarker.self), policyClient: client, preferences: MockDNSProxyPreferences())
        
        _ = try? await service.savePolicy()
        _ = try? await service.setEnabled(true)
        
        #expect(client.requestCount == 0)
    }
    
    @Test @MainActor
    func `A host that names only the NetworkFilter extension never saves a DNS proxy configuration`() async throws {
        let host = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.agnidia.wardaxis",
            SystemExtensionComponent.networkFilter.infoPlistKey: "com.agnidia.wardaxis.networkfilter"
        ])
        let service = DNSProxyConfigurationService(bundle: host.bundle, policyClient: MockDNSProxyPolicyClient(), preferences: MockDNSProxyPreferences())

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

    // MARK: - Policy delivery after a save
    
    /// A service over a host that names the DNS proxy extension, a stored configuration and a
    /// policy client that records each document.
    @MainActor
    private struct Fixture {
        let host: TemporaryBundle
        let preferences: MockDNSProxyPreferences
        let client: MockDNSProxyPolicyClient
        let service: DNSProxyConfigurationService
        
        init(
            stored: MockDNSProxyPreferences,
            client: MockDNSProxyPolicyClient = MockDNSProxyPolicyClient(),
            policyDocument: Data? = DNSProxyConfigurationServiceTests.document
        ) throws {
            host = try TemporaryBundle(info: [
                "CFBundleIdentifier": "com.example.host",
                SystemExtensionComponent.dnsProxy.infoPlistKey: DNSProxyConfigurationServiceTests.ownID
            ])
            preferences = stored
            self.client = client
            service = DNSProxyConfigurationService(
                bundle: host.bundle,
                policyDocument: policyDocument,
                policyClient: client,
                preferences: stored,
                retrySchedule: Array(repeating: .milliseconds(1), count: 5)
            )
        }
    }
    
    /// The sends of a delivery that never gets an answer: one, and one after each wait of the schedule.
    private static let allAttempts = 6
    
    @MainActor
    private static func stored(provider: String? = ownID, isEnabled: Bool = true, document: Data?) -> MockDNSProxyPreferences {
        guard let provider else { return MockDNSProxyPreferences() }
        return MockDNSProxyPreferences(providerBundleIdentifier: provider, isEnabled: isEnabled, policyDocument: document)
    }
    
    @Test @MainActor
    func `A changed policy is saved, and one delivery follows the save`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)))
        
        let state = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(fixture.preferences.saveCount == 1)
        #expect(fixture.client.requestCount == 1)
        #expect(fixture.client.documents == [Self.document])
    }
    
    @Test @MainActor
    func `An unchanged policy in the own enabled configuration saves nothing and still sends it once`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Self.document))
        
        let state = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(fixture.preferences.saveCount == 0)
        #expect(fixture.client.documents == [Self.document])
    }
    
    @Test @MainActor
    func `Each save of an enabled own configuration sends again, so a provider that missed one catches up`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Self.document))
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == 2)
    }
    
    @Test @MainActor
    func `A disabled own configuration, a foreign one and none send nothing and are not saved`() async throws {
        let cases: [(MockDNSProxyPreferences, DNSProxyConfigurationState)] = [
            (Self.stored(isEnabled: false, document: Data("old".utf8)), .saved(Self.configuration(isEnabled: false, document: Data("old".utf8)))),
            (Self.stored(provider: "com.evil.dnsproxy", document: nil), .foreign),
            (Self.stored(provider: nil, document: nil), .notConfigured)
        ]
        
        for (stored, expected) in cases {
            let fixture = try Fixture(stored: stored)
            
            let state = try await fixture.service.savePolicy()
            await fixture.service.pendingDelivery()
            
            #expect(state == expected)
            #expect(fixture.preferences.saveCount == 0)
            #expect(fixture.client.requestCount == 0)
        }
    }
    
    @Test @MainActor
    func `A failed save passes its error on and sends nothing`() async throws {
        let stored = Self.stored(document: Data("old".utf8))
        stored.saveError = NSError(domain: NEDNSProxyErrorDomain, code: NEDNSProxyManagerError.configurationStale.rawValue)
        let fixture = try Fixture(stored: stored)
        
        await #expect(throws: DNSProxyConfigurationError.configurationStale) {
            _ = try await fixture.service.savePolicy()
        }
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == 0)
    }
    
    @Test @MainActor
    func `A failed load passes its error on and sends nothing`() async throws {
        let stored = Self.stored(document: Data("old".utf8))
        stored.loadError = NSError(domain: NEDNSProxyErrorDomain, code: NEDNSProxyManagerError.configurationInvalid.rawValue)
        let fixture = try Fixture(stored: stored)
        
        await #expect(throws: DNSProxyConfigurationError.configurationInvalid) {
            _ = try await fixture.service.savePolicy()
        }
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == 0)
    }
    
    @Test(arguments: [
        DNSProxyPolicyError.unsupportedPlatform, .invalidConfiguration, .documentTooLarge, .notRunning, .peerRejected, .timedOut, .invalidReply
    ])
    @MainActor
    func `A delivery error never fails the save`(error: DNSProxyPolicyError) async throws {
        let fixture = try Fixture(
            stored: Self.stored(document: Data("old".utf8)),
            client: MockDNSProxyPolicyClient(error: error)
        )
        
        let state = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(fixture.client.documents.first == Self.document)
        #expect(fixture.client.requestCount == (error == .notRunning || error == .timedOut ? Self.allAttempts : 1))
    }
    
    @Test(arguments: DNSPolicyApplyOutcome.allCases)
    @MainActor
    func `Every outcome the provider answers leaves the save successful`(outcome: DNSPolicyApplyOutcome) async throws {
        let fixture = try Fixture(
            stored: Self.stored(document: Data("old".utf8)),
            client: MockDNSProxyPolicyClient(outcome: outcome)
        )
        
        let state = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(fixture.client.requestCount == (outcome == .notRunning ? Self.allAttempts : 1))
    }
    
    @Test @MainActor
    func `No policy is sent as empty data, so the provider returns to its baseline`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Self.document), policyDocument: nil)
        
        let state = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration()))
        #expect(fixture.client.documents == [Data()])
    }
    
    @Test @MainActor
    func `A document over the size bound is saved but never sent`() async throws {
        let oversize = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1)
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)), policyDocument: oversize)
        
        let state = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: oversize)))
        #expect(fixture.client.requestCount == 0)
    }
    
    @Test @MainActor
    func `A document at the size bound is sent whole`() async throws {
        let atBound = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize)
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)), policyDocument: atBound)
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.documents == [atBound])
    }
    
    @Test @MainActor
    func `The save returns before the delivery ends`() async throws {
        let client = MockDNSProxyPolicyClient()
        client.holdsRequests = true
        let fixture = try Fixture(stored: Self.stored(document: Self.document), client: client)
        
        let state = try await fixture.service.savePolicy()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        client.releaseRequests()
        await fixture.service.pendingDelivery()
        #expect(client.documents == [Self.document])
    }
    
    @Test @MainActor
    func `A cancelled caller still has its document sent, and the request is not cancelled`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)))
        let service = fixture.service
        
        let caller = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.savePolicy()
        }
        let state = try await caller.value
        await service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(fixture.client.documents == [Self.document])
        #expect(fixture.client.cancelledRequestCount == 0)
    }
    
    @Test @MainActor
    func `Enabling over the own configuration writes the document and sends it`() async throws {
        let fixture = try Fixture(stored: Self.stored(isEnabled: false, document: Data("old".utf8)))
        
        let state = try await fixture.service.setEnabled(true)
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(fixture.preferences.saveCount == 1)
        #expect(fixture.client.documents == [Self.document])
    }
    
    @Test @MainActor
    func `Enabling creates a configuration and sends the document, since the provider starts from what it stored`() async throws {
        let fixture = try Fixture(stored: Self.stored(provider: nil, document: nil))
        
        let state = try await fixture.service.setEnabled(true)
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(fixture.preferences.saveCount == 1)
        #expect(fixture.client.documents == [Self.document])
    }
    
    @Test @MainActor
    func `Disabling sends nothing`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Self.document))
        
        _ = try await fixture.service.setEnabled(false)
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == 0)
    }
    
    // MARK: - Retry while the provider starts
    
    @Test @MainActor
    func `A provider that is not running twice and then answers gets the document three times`() async throws {
        let fixture = try Fixture(stored: Self.stored(provider: nil, document: nil))
        fixture.client.setScript([.success(.notRunning), .failure(.notRunning), .success(.applied)])
        
        _ = try await fixture.service.setEnabled(true)
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.documents == [Self.document, Self.document, Self.document])
    }
    
    @Test @MainActor
    func `A provider that never runs gets six sends and no more`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)), client: MockDNSProxyPolicyClient(outcome: .notRunning))
        
        let state = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(state == .saved(Self.configuration(document: Self.document)))
        #expect(fixture.client.requestCount == Self.allAttempts)
        #expect(DNSProxyConfigurationService.defaultRetrySchedule == [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)])
        #expect(DNSProxyConfigurationService.defaultRetrySchedule.count + 1 == Self.allAttempts)
    }
    
    @Test @MainActor
    func `A timeout retries like a provider that is not running yet`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)))
        fixture.client.setScript([.failure(.timedOut), .failure(.timedOut), .success(.applied)])
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == 3)
    }
    
    @Test @MainActor
    func `Saves that come while a delivery runs send once more, never two at the same time`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)))
        fixture.client.holdsRequests = true
        
        _ = try await fixture.service.savePolicy()
        // The first send is in flight before the next saves come; a save before it started is covered by it.
        for _ in 0..<10_000 where fixture.client.requestCount == 0 {
            await Task.yield()
        }
        #expect(fixture.client.requestCount == 1)
        _ = try await fixture.service.savePolicy()
        _ = try await fixture.service.savePolicy()
        fixture.client.releaseRequests()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == 2)
        #expect(fixture.client.peakConcurrentRequests == 1)
        #expect(fixture.client.documents == [Self.document, Self.document])
    }
    
    @Test @MainActor
    func `A removal of the own enabled configuration sends no policy first, and then removes`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Self.document))
        
        try await fixture.service.remove()
        
        #expect(fixture.client.documents == [Data()])
        #expect(fixture.preferences.removeCount == 1)
    }
    
    @Test(arguments: [DNSProxyPolicyError.notRunning, .timedOut, .peerRejected])
    @MainActor
    func `A failed clearing send never blocks the removal, and is not retried`(error: DNSProxyPolicyError) async throws {
        let fixture = try Fixture(stored: Self.stored(document: Self.document), client: MockDNSProxyPolicyClient(error: error))
        
        try await fixture.service.remove()
        
        #expect(fixture.client.requestCount == 1)
        #expect(fixture.preferences.removeCount == 1)
    }
    
    @Test @MainActor
    func `A disabled or missing configuration is removed without a send`() async throws {
        let disabled = try Fixture(stored: Self.stored(isEnabled: false, document: Self.document))
        let absent = try Fixture(stored: Self.stored(provider: nil, document: nil))
        
        try await disabled.service.remove()
        try await absent.service.remove()
        
        #expect(disabled.client.requestCount == 0)
        #expect(absent.client.requestCount == 0)
        #expect(disabled.preferences.removeCount == 1)
    }
    
    @Test @MainActor
    func `A removal ends a delivery that is still running, so the document is not sent after the empty one`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)), client: MockDNSProxyPolicyClient(outcome: .notRunning))
        
        _ = try await fixture.service.savePolicy()
        try await fixture.service.remove()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.documents.last == Data())
    }
    
    @Test @MainActor
    func `A not-running error retries the same way as a not-running outcome`() async throws {
        let fixture = try Fixture(
            stored: Self.stored(document: Data("old".utf8)),
            client: MockDNSProxyPolicyClient(error: .notRunning)
        )
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == Self.allAttempts)
    }
    
    @Test(arguments: [
        DNSPolicyApplyOutcome.applied, .unchanged, .refused, .replayRefused, .tooLarge, .busy, .notPersisted
    ])
    @MainActor
    func `Any other outcome ends the delivery at the first send`(outcome: DNSPolicyApplyOutcome) async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)), client: MockDNSProxyPolicyClient(outcome: outcome))
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == 1)
    }
    
    @Test(arguments: [
        DNSProxyPolicyError.unsupportedPlatform, .invalidConfiguration, .documentTooLarge, .peerRejected, .invalidReply
    ])
    @MainActor
    func `Any other error ends the delivery at the first send`(error: DNSProxyPolicyError) async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)), client: MockDNSProxyPolicyClient(error: error))
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.client.requestCount == 1)
    }
    
    @Test @MainActor
    func `A cancelled caller does not shorten the retries`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)), client: MockDNSProxyPolicyClient(outcome: .notRunning))
        let service = fixture.service
        
        let caller = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.savePolicy()
        }
        _ = try await caller.value
        await service.pendingDelivery()
        
        #expect(fixture.client.requestCount == Self.allAttempts)
        #expect(fixture.client.cancelledRequestCount == 0)
    }
    
    @Test @MainActor
    func `Disabling and a refused foreign configuration send nothing`() async throws {
        let own = try Fixture(stored: Self.stored(document: Self.document))
        let foreign = try Fixture(stored: Self.stored(provider: "com.evil.dnsproxy", document: nil))
        
        _ = try await own.service.setEnabled(false)
        await #expect(throws: DNSProxyConfigurationError.foreignConfiguration) {
            _ = try await foreign.service.setEnabled(true)
        }
        await own.service.pendingDelivery()
        await foreign.service.pendingDelivery()
        
        #expect(own.client.requestCount == 0)
        #expect(foreign.client.requestCount == 0)
        #expect(foreign.preferences.saveCount == 0)
    }
    
    @Test @MainActor
    func `An empty provider protocol with nothing saved reads as not configured, never as foreign`() async throws {
        let fixture = try Fixture(stored: MockDNSProxyPreferences(providerBundleIdentifier: "", isEnabled: false, policyDocument: nil))
        
        #expect(try await fixture.service.load() == .notConfigured)
    }
    
    @Test @MainActor
    func `The save keeps the display name and the policy document under the key the provider reads`() async throws {
        let fixture = try Fixture(stored: Self.stored(document: Data("old".utf8)))
        
        _ = try await fixture.service.savePolicy()
        
        let stored = fixture.preferences.stored
        #expect(stored.providerBundleIdentifier == Self.ownID)
        #expect(stored.isEnabled)
        #expect(stored.providerConfiguration?[ProviderPolicyConfiguration.policyKey] as? Data == Self.document)
    }
    
    @Test @MainActor
    func `Removing deletes only an existing configuration`() async throws {
        let present = try Fixture(stored: Self.stored(document: Self.document))
        let absent = try Fixture(stored: Self.stored(provider: nil, document: nil))
        
        try await present.service.remove()
        try await absent.service.remove()
        
        #expect(present.preferences.removeCount == 1)
        #expect(absent.preferences.removeCount == 0)
    }
    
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
