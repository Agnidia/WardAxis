//
//  ConsentSettingsModelTests.swift
//
//  Created on 17.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
@testable import WardAxis

/// Trust boundary: the user to every protection. Withdrawing removes the consent record before any
/// removal, so no gate passes while the protection is taken down, and a failure never leaves consent
/// in place or a protection silently on.
@Suite("ConsentSettingsModel")
@MainActor
struct ConsentSettingsModelTests {
    @Test
    func `The list shows only the granted components of this platform`() async {
        let available = ConsentComponent.availableOnThisPlatform
        let all = Harness(granted: Set(ConsentComponent.allCases))
        let none = Harness()
        let first = Harness(granted: [available[0]])
        
        await all.model.refreshConsent()
        await none.model.refreshConsent()
        await first.model.refreshConsent()
        
        #expect(all.model.grantedComponents == available)
        #expect(none.model.grantedComponents.isEmpty)
        #expect(first.model.grantedComponents == [available[0]])
    }
    
    @Test
    func `Nothing is listed before the store is read`() {
        let harness = Harness(granted: Set(ConsentComponent.allCases))
        
        #expect(harness.model.grantedComponents.isEmpty)
        #expect(harness.consent.events.isEmpty)
    }
    
    @Test
    func `Withdrawing records the withdrawal before any removal or deactivation`() async {
        for component in ConsentComponent.allCases {
            let harness = Harness(granted: [component])
            
            await harness.model.withdraw(component)
            
            #expect(harness.probe.removalsAtWithdraw == [0], "\(component)")
            #expect(harness.consent.events == [.withdraw(component)])
            #expect(harness.totalRemovals >= 1, "\(component)")
        }
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `Network filter: the configuration is removed, then the extension is deactivated`() async {
        let harness = Harness(granted: [.networkFilter], extensionDeactivation: .init(events: [], finishes: false))
        
        let withdrawal = Task { await harness.model.withdraw(.networkFilter) }
        while harness.systemExtension.deactivateCount == 0 {
            await Task.yield()
        }
        #expect(harness.filter.removeCount == 1)
        #expect(harness.model.withdrawingComponent == .networkFilter)
        harness.systemExtension.finishPending()
        await withdrawal.value
        
        #expect(harness.systemExtension.deactivateCount == 1)
        #expect(harness.dnsExtension.deactivateCount == 0)
        #expect(harness.dnsProxy.removeCount == 0)
        #expect(harness.urlFilter.removeCount == 0)
        #expect(harness.tunnel.removeCount == 0)
        #expect(harness.model.withdrawingComponent == nil)
        #expect(harness.alerts.currentAlert == nil)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `DNS proxy: the configuration is removed, then its own extension is deactivated`() async {
        let harness = Harness(granted: [.dnsProxy], dnsExtensionDeactivation: .init(events: [], finishes: false))
        
        let withdrawal = Task { await harness.model.withdraw(.dnsProxy) }
        while harness.dnsExtension.deactivateCount == 0 {
            await Task.yield()
        }
        #expect(harness.dnsProxy.removeCount == 1)
        harness.dnsExtension.finishPending()
        await withdrawal.value
        
        #expect(harness.dnsExtension.deactivateCount == 1)
        #expect(harness.systemExtension.deactivateCount == 0)
        #expect(harness.filter.removeCount == 0)
        #expect(harness.alerts.currentAlert == nil)
    }
    
    @Test
    func `URL filter and packet tunnel remove only their own configuration`() async {
        let urlFilter = Harness(granted: [.urlFilter])
        let tunnel = Harness(granted: [.packetTunnel])
        
        await urlFilter.model.withdraw(.urlFilter)
        await tunnel.model.withdraw(.packetTunnel)
        
        #expect(urlFilter.urlFilter.removeCount == 1)
        #expect(urlFilter.tunnel.removeCount == 0)
        #expect(urlFilter.systemExtension.deactivateCount == 0)
        #expect(urlFilter.dnsExtension.deactivateCount == 0)
        #expect(tunnel.tunnel.removeCount == 1)
        #expect(tunnel.urlFilter.removeCount == 0)
        #expect(tunnel.systemExtension.deactivateCount == 0)
        #expect(urlFilter.alerts.currentAlert == nil)
        #expect(tunnel.alerts.currentAlert == nil)
    }
    
    @Test
    func `An unsupported platform is ignored`() async {
        let harness = Harness(
            granted: [.networkFilter, .dnsProxy, .urlFilter, .packetTunnel],
            extensionDeactivation: .init(events: [], error: .unsupportedPlatform),
            dnsExtensionDeactivation: .init(events: [], error: .unsupportedPlatform)
        )
        harness.filter.removeError = .unsupportedPlatform
        harness.dnsProxy.removeError = .unsupportedPlatform
        harness.urlFilter.removeError = .unsupportedPlatform
        harness.tunnel.removeError = .unsupportedPlatform
        
        for component in ConsentComponent.allCases {
            await harness.model.withdraw(component)
        }
        
        #expect(harness.alerts.currentAlert == nil)
        #expect(!harness.model.withdrawFailed)
        #expect(harness.consent.current.isEmpty)
    }
    
    @Test
    func `An extension removal that waits for the user is not a failure`() async {
        let harness = Harness(granted: [.networkFilter], extensionDeactivation: .approvedAndCompleted)
        
        await harness.model.withdraw(.networkFilter)
        
        #expect(harness.systemExtension.deactivateCount == 1)
        #expect(harness.alerts.currentAlert == nil)
        #expect(!harness.model.withdrawFailed)
    }
    
    @Test
    func `A configuration that cannot be removed shows the failure and keeps the consent withdrawn`() async {
        let harness = Harness(granted: [.urlFilter])
        harness.urlFilter.removeError = .configurationCannotBeRemoved
        
        await harness.model.withdraw(.urlFilter)
        
        #expect(harness.alerts.currentAlert == Self.failureAlert)
        #expect(harness.model.withdrawFailed)
        #expect(harness.consent.events == [.withdraw(.urlFilter)])
        #expect(harness.consent.current.isEmpty)
    }
    
    @Test
    func `A failed configuration removal does not stop the extension from being deactivated`() async {
        let harness = Harness(granted: [.dnsProxy])
        harness.dnsProxy.removeError = .configurationCannotBeRemoved
        
        await harness.model.withdraw(.dnsProxy)
        
        #expect(harness.dnsExtension.deactivateCount == 1)
        #expect(harness.alerts.currentAlert == Self.failureAlert)
    }
    
    @Test
    func `An extension removal that fails shows the failure`() async {
        let harness = Harness(granted: [.networkFilter], extensionDeactivation: .init(events: [], error: .authorizationRequired))
        
        await harness.model.withdraw(.networkFilter)
        
        #expect(harness.filter.removeCount == 1)
        #expect(harness.alerts.currentAlert == Self.failureAlert)
        #expect(harness.model.withdrawFailed)
    }
    
    @Test
    func `A consent that cannot be withdrawn still turns the protection off and shows the failure`() async {
        let harness = Harness(granted: [.urlFilter])
        harness.consent.error = .removeFailed
        
        await harness.model.withdraw(.urlFilter)
        
        #expect(harness.consent.events == [.withdraw(.urlFilter)])
        #expect(harness.urlFilter.removeCount == 1)
        #expect(harness.alerts.currentAlert == Self.failureAlert)
        #expect(harness.model.withdrawFailed)
    }
    
    @Test
    func `After a withdrawal the list no longer shows the component`() async {
        let available = ConsentComponent.availableOnThisPlatform
        let harness = Harness(granted: Set(available))
        await harness.model.refreshConsent()
        #expect(harness.model.grantedComponents == available)
        
        await harness.model.withdraw(available[0])
        
        #expect(harness.model.grantedComponents == Array(available.dropFirst()))
        #expect(!harness.model.withdrawFailed)
    }
    
    @Test
    func `A new withdrawal clears the last failure`() async {
        let harness = Harness(granted: [.urlFilter, .packetTunnel])
        harness.urlFilter.removeError = .configurationCannotBeRemoved
        await harness.model.withdraw(.urlFilter)
        #expect(harness.model.withdrawFailed)
        
        await harness.model.withdraw(.packetTunnel)
        
        #expect(!harness.model.withdrawFailed)
    }
    
    private static var failureAlert: InAppAlert {
        .banner(message: L.Consent.withdrawFailedMessage, type: .error)
    }
}

// MARK: - Harness

/// A model over in-memory doubles, with the doubles kept for the checks.
@MainActor
private struct Harness {
    let model: ConsentSettingsModel
    let consent: MockConsentService
    let probe: RemovalProbe
    let filter = MockFilterConfigurationService()
    let systemExtension: MockSystemExtensionService
    let dnsProxy = MockDNSProxyConfigurationService()
    let dnsExtension: MockSystemExtensionService
    let urlFilter = MockURLFilterConfigurationService()
    let tunnel = MockPacketTunnelConfigurationService()
    let alerts = MockAlertManager()
    
    init(
        granted: Set<ConsentComponent> = [],
        extensionDeactivation: MockSystemExtensionService.Script = .completed,
        dnsExtensionDeactivation: MockSystemExtensionService.Script = .completed
    ) {
        consent = MockConsentService(granted: granted)
        probe = RemovalProbe(consent: consent)
        systemExtension = MockSystemExtensionService(deactivation: extensionDeactivation)
        dnsExtension = MockSystemExtensionService(deactivation: dnsExtensionDeactivation)
        // Installed, so that deactivation runs; the mock reports `.notInstalled` by default.
        systemExtension.setInstallState(.success(.enabled))
        dnsExtension.setInstallState(.success(.enabled))
        model = ConsentSettingsModel(
            consent: probe,
            withdrawal: ProtectionWithdrawal(
                filterConfiguration: filter,
                networkFilterExtension: systemExtension,
                dnsProxyConfiguration: dnsProxy,
                dnsProxyExtension: dnsExtension,
                urlFilterConfiguration: urlFilter,
                packetTunnelConfiguration: tunnel
            ),
            alertManager: alerts
        )
        probe.count = { [filter, dnsProxy, urlFilter, tunnel, systemExtension, dnsExtension] in
            Self.removals(filter, dnsProxy, urlFilter, tunnel, systemExtension, dnsExtension)
        }
    }
    
    /// Everything a withdrawal can do to a protection.
    var totalRemovals: Int {
        Self.removals(filter, dnsProxy, urlFilter, tunnel, systemExtension, dnsExtension)
    }
    
    private static func removals(
        _ filter: MockFilterConfigurationService,
        _ dnsProxy: MockDNSProxyConfigurationService,
        _ urlFilter: MockURLFilterConfigurationService,
        _ tunnel: MockPacketTunnelConfigurationService,
        _ systemExtension: MockSystemExtensionService,
        _ dnsExtension: MockSystemExtensionService
    ) -> Int {
        filter.removeCount + dnsProxy.removeCount + urlFilter.removeCount + tunnel.removeCount
            + systemExtension.deactivateCount + dnsExtension.deactivateCount
    }
}

/// Wraps the consent double and records how many removals had happened when a withdrawal reached it.
private final class RemovalProbe: ConsentServiceProtocol, Sendable {
    private let base: MockConsentService
    private let counter = Mutex<(@MainActor @Sendable () -> Int)?>(nil)
    private let seen = Mutex<[Int]>([])
    
    init(consent: MockConsentService) {
        base = consent
    }
    
    var count: (@MainActor @Sendable () -> Int)? {
        get { counter.withLock { $0 } }
        set { counter.withLock { $0 = newValue } }
    }
    
    var removalsAtWithdraw: [Int] {
        seen.withLock { $0 }
    }
    
    func hasConsent(for component: ConsentComponent) async -> Bool {
        await base.hasConsent(for: component)
    }
    
    func granted() async -> Set<ConsentComponent> {
        await base.granted()
    }
    
    func grant(_ component: ConsentComponent) async throws(ConsentError) {
        try await base.grant(component)
    }
    
    func withdraw(_ component: ConsentComponent) async throws(ConsentError) {
        if let count {
            let removals = await count()
            seen.withLock { $0.append(removals) }
        }
        try await base.withdraw(component)
    }
    
    func changes() async -> AsyncStream<Void> {
        await base.changes()
    }
}
