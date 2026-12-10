//
//  FilterConfigurationServiceTests.swift
//
//  Created on 03.12.2026.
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

@Suite("Filter configuration service")
struct FilterConfigurationServiceTests {
    private static let ownID = MockFilterConfigurationService.providerIdentifier
    
    @Test
    func `The app saves socket flows only, to its own provider`() {
        let configuration = FilterConfiguration.make(providerBundleIdentifier: Self.ownID, isEnabled: true)
        
        #expect(configuration.providerBundleIdentifier == Self.ownID)
        #expect(configuration.isEnabled)
        #expect(configuration.filterSockets)
        #expect(!configuration.filterPackets)
    }
    
    @Test
    func `With no policy the provider gets no vendor configuration`() {
        #expect(FilterConfiguration.make(providerBundleIdentifier: Self.ownID, isEnabled: true).policyDocument == nil)
        #expect(ProviderPolicyConfiguration.dictionary(for: nil) == nil)
    }
    
    @Test
    func `A policy document is saved under the key the provider reads, and nothing else`() throws {
        let document = Data("{}".utf8)
        let vendor = try #require(ProviderPolicyConfiguration.dictionary(for: document))
        
        #expect(vendor.count == 1)
        #expect(vendor[ProviderPolicyConfiguration.policyKey] as? Data == document)
    }
    
    @Test
    func `The demo policy is off unless the launch argument is present`() {
        #expect(DemoFilterPolicy.document(arguments: ["WardAxis"]) == nil)
        #expect(DemoFilterPolicy.document(arguments: ["WardAxis", DemoFilterPolicy.launchArgument + "X"]) == nil)
    }
    
    @Test
    func `The demo policy replaces the provider's audit baseline and drops curl`() throws {
        let document = try #require(DemoFilterPolicy.document(arguments: ["WardAxis", DemoFilterPolicy.launchArgument]))
        let store = PolicySnapshotStore()
        
        let outcome = ProviderPolicyLoader.load(ProviderPolicyDocument(providerConfiguration: ProviderPolicyConfiguration.dictionary(for: document)), into: store)
        
        #expect(outcome == .saved(identifier: "demo-deny-curl", revision: 3))
        #expect(store.current?.mode == .enforce)
        #expect(DemoFilterPolicy.policy.revision > ProviderPolicyLoader.baseline.revision)
    }
    
    @Test
    func `The lookup probe policy is revision 7 with host rules only`() throws {
        let arguments = ["WardAxis", DemoFilterPolicy.launchArgument, DemoFilterPolicy.lookupProbeLaunchArgument, DemoFilterPolicy.unreachableResolverLaunchArgument]
        let document = try #require(DemoFilterPolicy.document(arguments: arguments))
        let store = PolicySnapshotStore()
        
        let outcome = ProviderPolicyLoader.load(ProviderPolicyDocument(providerConfiguration: ProviderPolicyConfiguration.dictionary(for: document)), into: store)
        
        #expect(outcome == .saved(identifier: "demo-deny-hosts", revision: 7))
        // The tunnel decides with an unknown application, so an application rule would deny everything.
        #expect(DemoFilterPolicy.policyWithProbeBlock.rules.allSatisfy { $0.match.application == nil })
        let hosts = DemoFilterPolicy.policyWithProbeBlock.rules.flatMap { $0.match.destinationHosts ?? [] }
        #expect(hosts.contains(DemoFilterPolicy.probeBlockedHost))
        #expect(hosts.contains(DemoFilterPolicy.blockedHost))
        #expect(DemoFilterPolicy.policyWithProbeBlock.revision > DemoFilterPolicy.policyWithUnreachableResolver.revision)
    }
    
    @Test
    func `The lookup probe argument alone saves no policy`() {
        #expect(DemoFilterPolicy.document(arguments: ["WardAxis", DemoFilterPolicy.lookupProbeLaunchArgument]) == nil)
    }

#if os(iOS) || os(tvOS)
    @Test
    func `The lookup probe keeps only the class of a resolver result`() {
        #expect(DemoLookupProbe.outcome(of: 0) == .resolves)
        #expect(DemoLookupProbe.outcome(of: EAI_NONAME) == .notFound)
        #expect(DemoLookupProbe.outcome(of: EAI_AGAIN) == .failed)
        #expect(DemoLookupProbe.outcome(of: EAI_FAIL) == .failed)
    }
#endif

    @Test
    func `No saved configuration reads as not configured`() {
        #expect(FilterConfigurationService.state(of: nil, ownProviderIdentifier: Self.ownID) == .notConfigured)
    }
    
    @Test
    func `A configuration naming the app's own provider is the app's`() {
        let configuration = FilterConfiguration.make(providerBundleIdentifier: Self.ownID, isEnabled: false)
        
        #expect(FilterConfigurationService.state(of: configuration, ownProviderIdentifier: Self.ownID) == .saved(configuration))
    }
    
    @Test(arguments: [
        "",
        "com.example.host.networkfilterx",
        "com.example.host.dnsproxy",
        "COM.EXAMPLE.HOST.NETWORKFILTER",
        "com.example.host.networkfilter ",
        "com.evil.networkfilter",
    ])
    func `Any other provider is foreign`(provider: String) {
        let configuration = FilterConfiguration.make(providerBundleIdentifier: provider, isEnabled: true)
        
        #expect(FilterConfigurationService.state(of: configuration, ownProviderIdentifier: Self.ownID) == .foreign)
    }
    
    @Test
    func `A logged error never carries an OS code`() {
        #expect(FilterConfigurationError.unknown(code: 4242).logName == "unknown")
        #expect(FilterConfigurationError.permissionDenied.logName == "permissionDenied")
    }
    
    @Test
    func `Own calls silence change notifications until the quiet period ends`() {
        let start = ContinuousClock.Instant.now
        var window = OwnChangeWindow()
        #expect(window.shouldDeliver(at: start))
        
        window.begin()
        #expect(!window.shouldDeliver(at: start))
        
        window.end(at: start)
        #expect(!window.shouldDeliver(at: start + .milliseconds(500)))
        #expect(window.shouldDeliver(at: start + OwnChangeWindow.quietPeriod))
    }
    
    @Test
    func `Overlapping own calls stay silent until the last one ends`() {
        let start = ContinuousClock.Instant.now
        var window = OwnChangeWindow()
        
        window.begin()
        window.begin()
        window.end(at: start)
        #expect(!window.shouldDeliver(at: start + .seconds(5)))
        
        window.end(at: start + .seconds(5))
        #expect(window.shouldDeliver(at: start + .seconds(5) + OwnChangeWindow.quietPeriod))
    }
    
    @Test @MainActor
    func `An invalid identifier refuses every call`() async {
        let service = FilterConfigurationService(bundle: TestBundle.unitTests)

#if os(macOS)
        let expected = FilterConfigurationError.invalidIdentifier
#else
        let expected = FilterConfigurationError.unsupportedPlatform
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
    @Test(arguments: [
        (NEFilterManagerError.configurationInvalid, FilterConfigurationError.configurationInvalid),
        (.configurationDisabled, .configurationDisabled),
        (.configurationStale, .configurationStale),
        (.configurationCannotBeRemoved, .configurationCannotBeRemoved),
        (.configurationPermissionDenied, .permissionDenied),
        (.configurationInternalError, .internalError)
    ])
    func `Each OS error code maps to its case`(code: NEFilterManagerError, expected: FilterConfigurationError) {
        let error = NSError(domain: NEFilterErrorDomain, code: code.rawValue)
        
        #expect(FilterConfigurationService.map(error) == expected)
    }
    
    @Test
    func `An out-of-range OS code maps to unknown`() {
        #expect(FilterConfigurationService.map(NSError(domain: NEFilterErrorDomain, code: 9999)) == .unknown(code: 9999))
    }
    
    @Test
    func `An error from another domain never maps to a known case`() {
        let code = NEFilterManagerError.configurationPermissionDenied.rawValue
        
        #expect(FilterConfigurationService.map(NSError(domain: NSCocoaErrorDomain, code: code)) == .unknown(code: code))
    }
#endif

    @Test
    func `A changed policy is saved only into the app's own enabled configuration`() {
        let document = Data("new".utf8)
        let enabled = FilterConfiguration.make(providerBundleIdentifier: Self.ownID, isEnabled: true, policyDocument: Data("old".utf8))
        
        let update = FilterConfigurationService.policyUpdate(of: .saved(enabled), policyDocument: document)
        
        #expect(update == .make(providerBundleIdentifier: Self.ownID, isEnabled: true, policyDocument: document))
        // Removing the document is a change too: the provider then returns to its baseline.
        #expect(FilterConfigurationService.policyUpdate(of: .saved(enabled), policyDocument: nil)?.policyDocument == nil)
        #expect(FilterConfigurationService.policyUpdate(of: .saved(enabled), policyDocument: nil) != nil)
    }
    
    @Test
    func `No policy save for a current, disabled, foreign or missing configuration`() {
        let document = Data("policy".utf8)
        let states: [FilterConfigurationState] = [
            .saved(.make(providerBundleIdentifier: Self.ownID, isEnabled: true, policyDocument: document)),
            .saved(.make(providerBundleIdentifier: Self.ownID, isEnabled: false)),
            .foreign,
            .notConfigured
        ]
        for state in states {
            #expect(FilterConfigurationService.policyUpdate(of: state, policyDocument: document) == nil)
        }
    }
    
    // MARK: - Serial calls
    
    @Test @MainActor
    func `Calls on the shared manager run one at a time, in arrival order`() async {
        let calls = SerialCalls()
        var events: [String] = []
        var gates: [Int: CheckedContinuation<Void, Never>] = [:]
        
        func call(_ index: Int) async {
            await calls.enter()
            defer { calls.leave() }
            events.append("start \(index)")
            await withCheckedContinuation { gates[index] = $0 }
            events.append("end \(index)")
        }
        
        let first = Task { await call(1) }
        let second = Task { await call(2) }
        while gates[1] == nil {
            await Task.yield()
        }
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(events == ["start 1"])
        
        gates[1]?.resume()
        while gates[2] == nil {
            await Task.yield()
        }
        gates[2]?.resume()
        await first.value
        await second.value
        
        #expect(events == ["start 1", "end 1", "start 2", "end 2"])
    }
}
