//
//  SystemDNSProxyPreferences.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
#if os(macOS)
import NetworkExtension

/// The system's DNS proxy preferences, through the shared `NEDNSProxyManager`.
@MainActor
final class SystemDNSProxyPreferences: DNSProxyPreferencesProtocol {
    /// Fetched per use, so building the container touches no system state.
    private var manager: NEDNSProxyManager {
        NEDNSProxyManager.shared()
    }
    
    var providerBundleIdentifier: String? {
        manager.providerProtocol?.providerBundleIdentifier
    }
    
    var providerConfiguration: [String: Any]? {
        manager.providerProtocol?.providerConfiguration
    }
    
    var isEnabled: Bool {
        manager.isEnabled
    }
    
    func load() async throws {
        try await manager.loadFromPreferences()
    }
    
    func stage(providerBundleIdentifier: String, providerConfiguration: [String: Any]?, displayName: String?, isEnabled: Bool) {
        let provider = NEDNSProxyProviderProtocol()
        provider.providerBundleIdentifier = providerBundleIdentifier
        provider.providerConfiguration = providerConfiguration
        manager.providerProtocol = provider
        manager.localizedDescription = displayName
        manager.isEnabled = isEnabled
    }
    
    func save() async throws {
        try await manager.saveToPreferences()
    }
    
    func remove() async throws {
        try await manager.removeFromPreferences()
    }
}
#else
/// Off macOS the service refuses every call before it reaches the preferences, so none of these runs.
@MainActor
final class SystemDNSProxyPreferences: DNSProxyPreferencesProtocol {
    var providerBundleIdentifier: String? {
        nil
    }
    
    var providerConfiguration: [String: Any]? {
        nil
    }
    
    var isEnabled: Bool {
        false
    }
    
    func load() async throws(DNSProxyConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func stage(providerBundleIdentifier _: String, providerConfiguration _: [String: Any]?, displayName _: String?, isEnabled _: Bool) {}
    
    func save() async throws(DNSProxyConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func remove() async throws(DNSProxyConfigurationError) {
        throw .unsupportedPlatform
    }
}
#endif
