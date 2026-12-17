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
        do throws(FilterConfigurationError) {
            try await filterConfiguration.remove()
            return .done
        } catch {
            return error == .unsupportedPlatform ? .unsupported : .failed
        }
    }
    
    private func removeDNSProxyConfiguration() async -> Outcome {
        do throws(DNSProxyConfigurationError) {
            try await dnsProxyConfiguration.remove()
            return .done
        } catch {
            return error == .unsupportedPlatform ? .unsupported : .failed
        }
    }
    
    private func removeURLFilterConfiguration() async -> Outcome {
        do throws(URLFilterConfigurationError) {
            try await urlFilterConfiguration.remove()
            return .done
        } catch {
            return error == .unsupportedPlatform ? .unsupported : .failed
        }
    }
    
    private func removePacketTunnelConfiguration() async -> Outcome {
        do throws(PacketTunnelConfigurationError) {
            try await packetTunnelConfiguration.remove()
            return .done
        } catch {
            return error == .unsupportedPlatform ? .unsupported : .failed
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
