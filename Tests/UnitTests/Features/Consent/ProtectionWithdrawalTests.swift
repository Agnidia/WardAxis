//
//  ProtectionWithdrawalTests.swift
//
//  Created on 17.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

/// Trust boundary: the app to the system. A withdrawal deactivates an extension only when the OS reports it
/// installed, so a component that was never activated does not ask the user for an administrator password.
@Suite("ProtectionWithdrawal")
@MainActor
struct ProtectionWithdrawalTests {
    @Test
    func `An extension that is not installed is not deactivated, and the withdrawal is done`() async {
        let harness = Harness()
        harness.systemExtension.setInstallState(.success(.notInstalled))
        
        let outcome = await harness.withdrawal.turnOff(.networkFilter)
        
        #expect(outcome == .done)
        #expect(harness.filter.removeCount == 1)
        #expect(harness.systemExtension.deactivateCount == 0)
    }
    
    @Test
    func `The DNS proxy extension that is not installed is not deactivated either`() async {
        let harness = Harness()
        harness.dnsExtension.setInstallState(.success(.notInstalled))
        
        let outcome = await harness.withdrawal.turnOff(.dnsProxy)
        
        #expect(outcome == .done)
        #expect(harness.dnsProxy.removeCount == 1)
        #expect(harness.dnsExtension.deactivateCount == 0)
    }
    
    @Test
    func `An installed extension is deactivated`() async {
        let harness = Harness()
        harness.systemExtension.setInstallState(.success(.enabled))
        
        let outcome = await harness.withdrawal.turnOff(.networkFilter)
        
        #expect(outcome == .done)
        #expect(harness.systemExtension.deactivateCount == 1)
    }
    
    @Test
    func `An extension that the OS no longer knows is treated as already removed`() async {
        let harness = Harness(extensionDeactivation: .init(events: [], error: .extensionNotFound))
        harness.systemExtension.setInstallState(.success(.enabled))
        
        let outcome = await harness.withdrawal.turnOff(.networkFilter)
        
        #expect(outcome == .done)
    }
    
    @Test
    func `An install state that cannot be read still runs the removal`() async {
        let harness = Harness()
        harness.systemExtension.setInstallState(.failure(.requestCanceled))
        
        let outcome = await harness.withdrawal.turnOff(.networkFilter)
        
        #expect(outcome == .done)
        #expect(harness.systemExtension.deactivateCount == 1)
    }
    
    @Test
    func `A component without an extension never reads the install state`() async {
        let harness = Harness()
        
        let outcome = await harness.withdrawal.turnOff(.urlFilter)
        
        #expect(outcome == .done)
        #expect(harness.urlFilter.removeCount == 1)
        #expect(harness.systemExtension.installStateCount == 0)
        #expect(harness.dnsExtension.installStateCount == 0)
    }
    
    @Test
    func `A failed configuration removal is reported as failed`() async {
        let harness = Harness()
        harness.tunnel.removeError = .configurationCannotBeRemoved
        
        let outcome = await harness.withdrawal.turnOff(.packetTunnel)
        
        #expect(outcome == .failed)
    }
}

@MainActor
private struct Harness {
    let withdrawal: ProtectionWithdrawal
    let filter = MockFilterConfigurationService()
    let systemExtension: MockSystemExtensionService
    let dnsProxy = MockDNSProxyConfigurationService()
    let dnsExtension = MockSystemExtensionService()
    let urlFilter = MockURLFilterConfigurationService()
    let tunnel = MockPacketTunnelConfigurationService()
    
    init(extensionDeactivation: MockSystemExtensionService.Script = .completed) {
        systemExtension = MockSystemExtensionService(deactivation: extensionDeactivation)
        withdrawal = ProtectionWithdrawal(
            filterConfiguration: filter,
            networkFilterExtension: systemExtension,
            dnsProxyConfiguration: dnsProxy,
            dnsProxyExtension: dnsExtension,
            urlFilterConfiguration: urlFilter,
            packetTunnelConfiguration: tunnel
        )
    }
}
