//
//  DNSProxyPreferencesProtocol.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The one in-memory copy of the DNS proxy configuration that macOS keeps, and the calls that load,
/// persist and remove it (`NEDNSProxyManager`). A seam, so the service's save, classification and
/// reload rules run in a unit test without the system's preferences.
///
/// Main actor: the manager is not `Sendable`, and the service serializes every call on it.
/// Stage, then save: staging changes the copy only, as setting a manager's properties does, and
/// nothing is stored before ``save()``.
@MainActor
protocol DNSProxyPreferencesProtocol {
    /// The provider of the copy; `nil` or empty when nothing is saved, as the manager hands out
    /// an empty provider protocol then.
    var providerBundleIdentifier: String? { get }
    /// The provider configuration of the copy. Untrusted until decoded.
    var providerConfiguration: [String: Any]? { get }
    var isEnabled: Bool { get }
    
    /// Replaces the copy from the system's stored configuration.
    func load() async throws
    
    /// Replaces the provider, its configuration, the name shown in System Settings and the flag in the copy.
    func stage(providerBundleIdentifier: String, providerConfiguration: [String: Any]?, displayName: String?, isEnabled: Bool)
    
    /// Stores the copy.
    func save() async throws
    
    /// Removes the stored configuration.
    func remove() async throws
}
