//
//  AppContainerTests.swift
//
//  Created on 07.05.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisManagement
import WardAxisTelemetry
@testable import WardAxis

@Suite("AppContainer")
@MainActor
struct AppContainerTests {
    @Test
    func `AppContainer.testing() wires every service slot to a mock`() {
        let container = AppContainer.testing()
        
        #expect(container.alertManager is MockAlertManager)
        #expect(container.logReaderService is MockLogReaderService)
        #expect(container.hapticFeedback is MockHapticFeedbackService)
        #expect(container.telemetry is MockTelemetryService)
        #expect(container.configurationService is MockConfigurationService)
        #expect(container.systemExtensionService is MockSystemExtensionService)
        #expect(container.filterConfigurationService is MockFilterConfigurationService)
        #expect(container.decisionEvents is MockDecisionEventService)
        #expect(container.providerDiagnostics is MockProviderDiagnosticsService)
        #expect(container.dnsProxyExtensionService is MockSystemExtensionService)
        #expect(container.dnsProxyConfigurationService is MockDNSProxyConfigurationService)
        #expect(container.urlFilterConfiguration is MockURLFilterConfigurationService)
        #expect(container.safariRulesStatus is MockSafariRulesStatusService)
        #expect(container.packetTunnelConfiguration is MockPacketTunnelConfigurationService)
        #expect(container.consent is MockConsentService)
    }
    
    @Test(arguments: [(ConsentComponent.networkFilter, true), (.dnsProxy, false)])
    func `Withdrawal removes the extension of the component withdrawn, never the other one`(
        component: ConsentComponent,
        isNetworkFilter: Bool
    ) async throws {
        let container = AppContainer.testing()
        let networkFilter = try #require(container.systemExtensionService as? MockSystemExtensionService)
        let dnsProxy = try #require(container.dnsProxyExtensionService as? MockSystemExtensionService)
        networkFilter.setInstallState(.success(.enabled))
        dnsProxy.setInstallState(.success(.enabled))
        
        _ = await container.protectionWithdrawal().turnOff(component)
        
        #expect(networkFilter.deactivateCount == (isNetworkFilter ? 1 : 0))
        #expect(dnsProxy.deactivateCount == (isNetworkFilter ? 0 : 1))
    }
    
    @Test
    func `The DNS proxy tab never shares an extension service with the Network Filter tab`() {
        let container = AppContainer.testing()
        
        #expect((container.dnsProxyExtensionService as AnyObject) !== (container.systemExtensionService as AnyObject))
    }
    
    @Test
    func `The production container wires the real DNS proxy services`() {
        let container = AppContainer.production()
        
        #expect(container.dnsProxyExtensionService is SystemExtensionService)
        #expect(container.dnsProxyConfigurationService is DNSProxyConfigurationService)
        #expect((container.dnsProxyExtensionService as AnyObject) !== (container.systemExtensionService as AnyObject))
    }
    
    @Test
    func `The production container wires the real URL filter service`() {
        let container = AppContainer.production()
        
        #expect(container.urlFilterConfiguration is URLFilterConfigurationService)
    }
    
    @Test
    func `The production container reads the Safari report from the App Group`() {
        let container = AppContainer.production()
        
        #expect(container.safariRulesStatus is SafariRulesStatusService)
    }
    
    @Test
    func `The production container keeps consent in the file store`() {
        let container = AppContainer.production()
        
        #expect(container.consent is ConsentStore)
    }
    
    @Test
    func `AppContainer.preview(configurationService:) shows the given configuration`() {
        let configuration = ManagedConfiguration(version: 3, values: ["theme": .string("dark")])
        let container = AppContainer.preview(configurationService: MockConfigurationService(configuration: configuration))
        
        #expect(container.configurationService.configuration == configuration)
    }
    
    @Test
    func `The production container starts with the feed idle and not rejected`() {
        let container = AppContainer.production()
        
        #expect(container.configurationService.configuration == nil)
        #expect(!container.configurationService.isIdentityRejected)
    }
}
