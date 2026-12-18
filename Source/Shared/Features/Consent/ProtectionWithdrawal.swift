//
//  ProtectionWithdrawal.swift
//
//  Created on 17.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Takes a protection down once its consent is withdrawn (ADR 0041 D5).
///
/// Trust boundary: the app to the system. The configuration goes first, so that no saved configuration
/// outlives the extension it names (ADR 0026 D4). The system extension is deactivated only when the OS
/// reports it installed: a removal of an extension that was never activated would still ask the user for
/// an administrator password.
struct ProtectionWithdrawal: Sendable {
    enum Outcome: Equatable, Sendable {
        case done
        case unsupported
        case failed
    }
    
    private let filterConfiguration: any FilterConfigurationServiceProtocol
    private let networkFilterExtension: any SystemExtensionServiceProtocol
    private let dnsProxyConfiguration: any DNSProxyConfigurationServiceProtocol
    private let dnsProxyExtension: any SystemExtensionServiceProtocol
    private let urlFilterConfiguration: any URLFilterConfigurationServiceProtocol
    private let packetTunnelConfiguration: any PacketTunnelConfigurationServiceProtocol
    
    init(
        filterConfiguration: any FilterConfigurationServiceProtocol,
        networkFilterExtension: any SystemExtensionServiceProtocol,
        dnsProxyConfiguration: any DNSProxyConfigurationServiceProtocol,
        dnsProxyExtension: any SystemExtensionServiceProtocol,
        urlFilterConfiguration: any URLFilterConfigurationServiceProtocol,
        packetTunnelConfiguration: any PacketTunnelConfigurationServiceProtocol
    ) {
        self.filterConfiguration = filterConfiguration
        self.networkFilterExtension = networkFilterExtension
        self.dnsProxyConfiguration = dnsProxyConfiguration
        self.dnsProxyExtension = dnsProxyExtension
        self.urlFilterConfiguration = urlFilterConfiguration
        self.packetTunnelConfiguration = packetTunnelConfiguration
    }
    
    /// Removes the configuration and, where the component has one, its extension. A failed step does not
    /// stop the next one. An `unsupportedPlatform` answer means there is nothing to remove.
    func turnOff(_ component: ConsentComponent) async -> Outcome {
        var outcomes: [Outcome] = []
        switch component {
        case .networkFilter:
            await outcomes.append(removeFilterConfiguration())
            await outcomes.append(deactivate(networkFilterExtension))
        case .dnsProxy:
            await outcomes.append(removeDNSProxyConfiguration())
            await outcomes.append(deactivate(dnsProxyExtension))
        case .urlFilter:
            await outcomes.append(removeURLFilterConfiguration())
        case .packetTunnel:
            await outcomes.append(removePacketTunnelConfiguration())
        }
        if outcomes.contains(.failed) {
            return .failed
        }
        return outcomes.contains(.done) ? .done : .unsupported
    }
    
    private func removeFilterConfiguration() async -> Outcome {
        await remove(unsupported: FilterConfigurationError.unsupportedPlatform) { () async throws(FilterConfigurationError) in
            try await filterConfiguration.remove()
        }
    }
    
    private func removeDNSProxyConfiguration() async -> Outcome {
        await remove(unsupported: DNSProxyConfigurationError.unsupportedPlatform) { () async throws(DNSProxyConfigurationError) in
            try await dnsProxyConfiguration.remove()
        }
    }
    
    private func removeURLFilterConfiguration() async -> Outcome {
        await remove(unsupported: URLFilterConfigurationError.unsupportedPlatform) { () async throws(URLFilterConfigurationError) in
            try await urlFilterConfiguration.remove()
        }
    }
    
    private func removePacketTunnelConfiguration() async -> Outcome {
        await remove(unsupported: PacketTunnelConfigurationError.unsupportedPlatform) { () async throws(PacketTunnelConfigurationError) in
            try await packetTunnelConfiguration.remove()
        }
    }
    
    /// Runs one configuration removal. `unsupported` is the service's answer for a platform without
    /// the configuration: nothing to remove, so not a failure.
    private func remove<E: Error & Equatable>(
        unsupported: E,
        _ removal: () async throws(E) -> Void
    ) async -> Outcome {
        do throws(E) {
            try await removal()
            return .done
        } catch {
            return error == unsupported ? .unsupported : .failed
        }
    }
    
    /// Follows the removal request to its end. An approval event only means the OS asks the user, so it
    /// is not read as a failure. If the state cannot be read, the removal still runs: that is the safe
    /// direction.
    private func deactivate(_ service: any SystemExtensionServiceProtocol) async -> Outcome {
        // An extension already uninstalling finishes at the next restart; a second request would ask
        // for the administrator password again.
        if let state = try? await service.installState(), state == .notInstalled || state == .uninstalling {
            return .done
        }
        do {
            for try await _ in service.deactivate() {}
            return .done
        } catch {
            switch SystemExtensionError(error) {
            case .unsupportedPlatform: return .unsupported
            case .extensionNotFound: return .done
            default: return .failed
            }
        }
    }
}
