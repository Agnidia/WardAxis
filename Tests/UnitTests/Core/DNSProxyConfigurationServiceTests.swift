//
//  DNSProxyConfigurationServiceTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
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
