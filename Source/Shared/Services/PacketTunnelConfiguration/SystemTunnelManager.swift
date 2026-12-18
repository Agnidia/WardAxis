//
//  SystemTunnelManager.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisPolicy
#if os(iOS) || os(tvOS)
import NetworkExtension

/// The system's tunnel preferences, through `NETunnelProviderManager`.
@MainActor
final class SystemTunnelManager: TunnelManagerProtocol {
    /// How long the app waits for the provider's reply to a message: the same bound as a channel
    /// call, because a provider that does not answer in it is treated as not running.
    static let messageTimeout = ProviderChannelLimits.callTimeout
    
    private var manager = NETunnelProviderManager()
    
    private var tunnelProtocol: NETunnelProviderProtocol? {
        manager.protocolConfiguration as? NETunnelProviderProtocol
    }
    
    var providerBundleIdentifier: String? {
        tunnelProtocol?.providerBundleIdentifier
    }
    
    var isEnabled: Bool {
        manager.isEnabled
    }
    
    var connectsOnDemand: Bool {
        guard manager.isOnDemandEnabled, let rules = manager.onDemandRules, rules.count == 1,
              let rule = rules.first as? NEOnDemandRuleConnect
        else {
            return false
        }
        return rule.interfaceTypeMatch == .any
    }
    
    var policyDocument: Data? {
        ProviderPolicyDocument(providerConfiguration: tunnelProtocol?.providerConfiguration).data
    }
    
    var status: PacketTunnelStatus {
        PacketTunnelStatus(manager.connection.status)
    }
    
    func load(preferring ownProviderIdentifier: String) async throws {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        manager = managers.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == ownProviderIdentifier }
            ?? managers.first
            ?? NETunnelProviderManager()
    }
    
    func stage(
        providerBundleIdentifier: String,
        displayName: String?,
        policyDocument: Data?,
        isEnabled: Bool,
        connectsOnDemand: Bool
    ) throws {
        let configuration = NETunnelProviderProtocol()
        configuration.providerBundleIdentifier = providerBundleIdentifier
        // Required by the system and shown in its VPN list; the tunnel has no server.
        configuration.serverAddress = displayName ?? providerBundleIdentifier
        configuration.providerConfiguration = ProviderPolicyConfiguration.dictionary(for: policyDocument)
        manager.protocolConfiguration = configuration
        manager.localizedDescription = displayName
        manager.isEnabled = isEnabled
        manager.onDemandRules = connectsOnDemand ? [NEOnDemandRuleConnect()] : []
        manager.isOnDemandEnabled = connectsOnDemand
    }
    
    func save() async throws {
        try await manager.saveToPreferences()
    }
    
    func remove() async throws {
        try await manager.removeFromPreferences()
    }
    
    func startTunnel() throws {
        try manager.connection.startVPNTunnel()
    }
    
    func stopTunnel() {
        manager.connection.stopVPNTunnel()
    }
    
    func sendProviderMessage(_ message: Data) async throws -> Data? {
        guard let session = manager.connection as? NETunnelProviderSession else {
            throw PacketTunnelConfigurationError.internalError
        }
        let gate = ExchangeGate<Data?, TunnelMessageFailure>()
        // `@Sendable`, so the closure does not inherit the main actor: the system calls it on its own queue.
        try session.sendProviderMessage(message) { @Sendable reply in
            gate.finish(.success(reply))
        }
        // A provider that never answers must not hold the call.
        let timeout = Task {
            try? await Task.sleep(for: Self.messageTimeout)
            gate.finish(.failure(.timedOut))
        }
        defer { timeout.cancel() }
        switch await gate.reply() {
        case .success(let reply): return reply
        case .failure: throw PacketTunnelConfigurationError.internalError
        }
    }
}

/// How a message to the provider failed. Only a timeout is raised here; the other cases are
/// required by ``ExchangeFailure`` and left to the gate's own use.
private enum TunnelMessageFailure: ExchangeFailure {
    case notRunning
    case peerRejected
    case timedOut
    case invalidReply
}

extension PacketTunnelStatus {
    init(_ status: NEVPNStatus) {
        self = switch status {
        case .invalid: .invalid
        case .disconnected: .disconnected
        case .connecting: .connecting
        case .connected: .connected
        case .reasserting: .reasserting
        case .disconnecting: .disconnecting
        @unknown default: .invalid
        }
    }
}

extension PacketTunnelConfigurationError {
    /// Maps an `NEVPNError`. The system has no code for a declined prompt: a save that fails with
    /// `configurationReadWriteFailed` is the user declining it (or a store that cannot be written,
    /// which the user cannot tell apart either), so only a save maps it to ``permissionDenied``.
    /// A removal that fails the same way is a configuration a profile owns. Total: a case the app
    /// does not know is `.unknown`.
    static func map(_ error: NEVPNError, during operation: Operation) -> PacketTunnelConfigurationError {
        switch error.code {
        case .configurationInvalid: .configurationInvalid
        case .configurationDisabled: .configurationDisabled
        case .configurationStale: .configurationStale
        case .configurationReadWriteFailed:
            switch operation {
            case .save: .permissionDenied
            case .remove: .configurationCannotBeRemoved
            case .other: .internalError
            }
        case .configurationUnknown, .connectionFailed: .internalError
        @unknown default: .unknown(code: error.errorCode)
        }
    }
    
    /// Maps any error thrown by a manager call; an error of another kind keeps only its code.
    static func map(_ error: any Error, during operation: Operation = .other) -> PacketTunnelConfigurationError {
        if let error = error as? PacketTunnelConfigurationError {
            return error
        }
        if let error = error as? NEVPNError {
            return map(error, during: operation)
        }
        return .unknown(code: (error as NSError).code)
    }
}
#else
/// On macOS the service refuses every call before it reaches the manager, so none of these runs.
@MainActor
final class SystemTunnelManager: TunnelManagerProtocol {
    var providerBundleIdentifier: String? {
        nil
    }
    
    var isEnabled: Bool {
        false
    }
    
    var connectsOnDemand: Bool {
        false
    }
    
    var policyDocument: Data? {
        nil
    }
    
    var status: PacketTunnelStatus {
        .invalid
    }
    
    func load(preferring _: String) async throws(PacketTunnelConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func stage(
        providerBundleIdentifier _: String,
        displayName _: String?,
        policyDocument _: Data?,
        isEnabled _: Bool,
        connectsOnDemand _: Bool
    ) throws(PacketTunnelConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func save() async throws(PacketTunnelConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func remove() async throws(PacketTunnelConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func startTunnel() throws(PacketTunnelConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func stopTunnel() {}
    
    func sendProviderMessage(_: Data) async throws(PacketTunnelConfigurationError) -> Data? {
        throw .unsupportedPlatform
    }
}

extension PacketTunnelConfigurationError {
    /// Maps any error thrown by a manager call; an error of another kind keeps only its code.
    static func map(_ error: any Error, during _: Operation = .other) -> PacketTunnelConfigurationError {
        if let error = error as? PacketTunnelConfigurationError {
            return error
        }
        return .unknown(code: (error as NSError).code)
    }
}
#endif

extension PacketTunnelConfigurationError {
    /// The call that failed, for the errors whose meaning depends on it.
    enum Operation: Sendable {
        case save
        case remove
        case other
    }
}
