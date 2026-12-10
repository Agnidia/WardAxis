//
//  TunnelManagerProtocol.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The one in-memory copy of the packet tunnel configuration that the system keeps, and the calls
/// that load, persist and remove it, start and stop the tunnel and message its provider
/// (`NETunnelProviderManager`). A seam, so the service's save, ownership and policy rules run in a
/// unit test without the system's preferences.
///
/// Main actor: the manager is shared mutable state, and the service serializes every call on it.
/// Stage, then save: staging changes the copy only, and nothing is stored before ``save()``.
@MainActor
protocol TunnelManagerProtocol {
    /// The provider of the copy; `nil` or empty when nothing is saved.
    var providerBundleIdentifier: String? { get }
    var isEnabled: Bool { get }
    /// `true` when the copy connects on demand with exactly one rule that connects on any network.
    var connectsOnDemand: Bool { get }
    /// The policy document in the copy's provider configuration; `nil` when it holds none.
    var policyDocument: Data? { get }
    var status: PacketTunnelStatus { get }
    
    /// Replaces the copy from the system's stored configuration: the one whose provider is
    /// `ownProviderIdentifier`, else any other, else an empty one.
    func load(preferring ownProviderIdentifier: String) async throws
    
    /// Sets the provider, the name shown in System Settings, the policy document, the enabled flag
    /// and connect-on-demand in the copy.
    func stage(
        providerBundleIdentifier: String,
        displayName: String?,
        policyDocument: Data?,
        isEnabled: Bool,
        connectsOnDemand: Bool
    ) throws
    
    /// Stores the copy. The first save of a configuration makes the system ask the user.
    func save() async throws
    
    /// Removes the stored configuration.
    func remove() async throws
    
    /// Asks the system to start the tunnel.
    func startTunnel() throws
    
    func stopTunnel()
    
    /// Sends `message` to the running provider and returns its reply.
    func sendProviderMessage(_ message: Data) async throws -> Data?
}
