//
//  PacketTunnelConfigurationServiceProtocol.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// What the system reports about the tunnel's connection.
enum PacketTunnelStatus: Equatable, Sendable {
    case invalid
    case disconnected
    case connecting
    case connected
    case reasserting
    case disconnecting
    
    /// `true` while the provider runs or is starting, so it can take a policy document.
    var isActive: Bool {
        switch self {
        case .connecting, .connected, .reasserting: true
        case .invalid, .disconnected, .disconnecting: false
        }
    }
}

/// The packet tunnel configuration the app saved with the system (`NETunnelProviderManager`).
struct PacketTunnelConfiguration: Equatable, Sendable {
    /// When `true`, the system may start the tunnel.
    var isEnabled: Bool
    /// When `true`, the system also starts the tunnel on its own, after a restart, on any network.
    var connectsOnDemand: Bool
    var status: PacketTunnelStatus
    
    init(isEnabled: Bool, connectsOnDemand: Bool? = nil, status: PacketTunnelStatus) {
        self.isEnabled = isEnabled
        self.connectsOnDemand = connectsOnDemand ?? isEnabled
        self.status = status
    }
    
    /// The protection is on only when the system will also bring it back: a configuration that is
    /// enabled while the user turned on-demand off in Settings runs until the next restart and then
    /// stays off, so the app does not call it on.
    var isOn: Bool {
        isEnabled && connectsOnDemand
    }
}

/// The saved configuration as the system reports it.
enum PacketTunnelConfigurationState: Equatable, Sendable {
    /// The app has saved no configuration.
    case notConfigured
    /// A configuration whose provider is the app's own PacketTunnel extension.
    case saved(PacketTunnelConfiguration)
    /// A configuration the app did not build: another provider. The app never adopts or changes
    /// it; it can only remove it.
    case foreign
}

/// Why a packet tunnel configuration call failed.
enum PacketTunnelConfigurationError: Error, Equatable, Sendable {
    /// The platform has no packet tunnel for this app (macOS).
    case unsupportedPlatform
    /// The PacketTunnel identifier in Info.plist failed validation.
    case invalidIdentifier
    /// The saved configuration names another provider; the app refuses to overwrite it.
    case foreignConfiguration
    /// The user declined the system prompt that allows the VPN configuration.
    case permissionDenied
    /// The provider refused the policy document the app sent, so it blocks every lookup until a
    /// valid one arrives.
    case policyRefused
    case configurationInvalid
    case configurationDisabled
    /// Another process changed the configuration since the app read it.
    case configurationStale
    /// An MDM profile owns the configuration.
    case configurationCannotBeRemoved
    /// An internal failure of the system, or a configuration that was not loaded.
    case internalError
    /// An error the app does not map; the value is the OS error code.
    case unknown(code: Int)
    
    /// A fixed name per case for `.public` logs; never an OS description or a code the OS chose.
    var logName: String {
        switch self {
        case .unsupportedPlatform: "unsupportedPlatform"
        case .invalidIdentifier: "invalidIdentifier"
        case .foreignConfiguration: "foreignConfiguration"
        case .permissionDenied: "permissionDenied"
        case .policyRefused: "policyRefused"
        case .configurationInvalid: "configurationInvalid"
        case .configurationDisabled: "configurationDisabled"
        case .configurationStale: "configurationStale"
        case .configurationCannotBeRemoved: "configurationCannotBeRemoved"
        case .internalError: "internalError"
        case .unknown: "unknown"
        }
    }
}

/// Saves, loads and removes the packet tunnel configuration. Main actor: `NETunnelProviderManager`
/// is shared mutable state, and the service serializes every call on it.
///
/// Trust boundary: TB2 and TB10 (ADR 0040). An enabled configuration sends every DNS lookup of the
/// device through the provider, and the system restarts it on its own, so only a user-confirmed
/// call enables it. The system stores the configuration; the app keeps no copy, and never logs the
/// policy document or a name.
@MainActor
protocol PacketTunnelConfigurationServiceProtocol: Sendable {
    /// Reloads the preferences, then reads the saved configuration. Read-only.
    func load() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState
    
    /// Reads the configuration and connection status from the copy the last call loaded, without
    /// reloading the preferences. Read-only. Fails closed: throws ``PacketTunnelConfigurationError/internalError``
    /// until a load succeeded, and again after a failed stage, save or removal left the copy out
    /// of step with what the system stored.
    func loadedState() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState
    
    /// Saves the configuration with `isEnabled`. Enabling stores the policy document in it, turns
    /// on connect-on-demand so the tunnel returns after a restart, and starts the tunnel; disabling
    /// turns on-demand off, saves, and stops the tunnel. Creates the configuration when none exists
    /// (the system asks the user to allow it); disabling when none exists saves nothing. Throws
    /// ``PacketTunnelConfigurationError/foreignConfiguration`` instead of changing a foreign one.
    func setEnabled(_ isEnabled: Bool) async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState
    
    /// Saves the app's policy document into its own enabled configuration when the saved one
    /// differs, and sends it to the running provider so it takes it up without a restart. Never
    /// enables, and never changes a disabled or foreign configuration.
    func savePolicy() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState
    
    /// Removes the saved configuration, foreign or not. Succeeds when none exists.
    func remove() async throws(PacketTunnelConfigurationError)
    
    /// Yields when the saved configuration changed, for example in System Settings, and after each
    /// successful save or removal through this service, so that every screen on it reads the result.
    /// The system's notification of the app's own call is dropped, because the reload that answers it
    /// would post the next one. Changes that arrive before the consumer is ready merge into one. Ends
    /// when the calling task is cancelled or the service is released.
    func configurationChanges() -> AsyncStream<Void>
    
    /// Yields when the connection status changed. Never dropped: reading the status posts nothing,
    /// so it cannot loop. Ends as ``configurationChanges()`` does.
    func statusChanges() -> AsyncStream<Void>
}
