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
        #expect(container.packetTunnelConfiguration is MockPacketTunnelConfigurationService)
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
