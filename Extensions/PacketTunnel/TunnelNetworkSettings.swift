//
//  TunnelNetworkSettings.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import NetworkExtension
import WardAxisDNS
import WardAxisDNSPolicy

/// The tunnel's network settings: DNS and nothing else (ADR 0040).
///
/// Trust boundary: TB10. The only route into the tunnel is the single host that is the tunnel's
/// DNS server, so no other traffic of the device enters it. The system is told to send every
/// lookup there (`matchDomains` with the empty domain), and fail-over to another resolver is left
/// off, so a lookup the tunnel does not answer fails instead of going around the policy.
enum TunnelNetworkSettings {
    /// Not routed anywhere. A packet tunnel needs a remote address, and one in the tunnel's own
    /// network could pull its own route out of the tunnel.
    private static let remoteAddress = "127.0.0.1"
    
    /// `includesDNS` is `false` only for the short window in which the tunnel reads the network's
    /// resolvers again (``DNSResolverReassertion``): the routes stay, and the system's lookups go
    /// to the network's own resolver, unfiltered, until the full settings are applied again.
    static func make(addresses: DNSTunnelAddresses = .standard, includesDNS: Bool = true) -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remoteAddress)
        settings.mtu = NSNumber(value: DNSTunnelLimits.mtu)
        
        let ipv4 = NEIPv4Settings(addresses: [addresses.ipv4InterfaceText], subnetMasks: ["255.255.255.255"])
        ipv4.includedRoutes = [NEIPv4Route(destinationAddress: addresses.ipv4ServerText, subnetMask: "255.255.255.255")]
        settings.ipv4Settings = ipv4
        
        let ipv6 = NEIPv6Settings(addresses: [addresses.ipv6InterfaceText], networkPrefixLengths: [128])
        ipv6.includedRoutes = [NEIPv6Route(destinationAddress: addresses.ipv6ServerText, networkPrefixLength: 128)]
        settings.ipv6Settings = ipv6
        
        guard includesDNS else {
            return settings
        }
        let dns = NEDNSSettings(servers: [addresses.ipv4ServerText, addresses.ipv6ServerText])
        dns.matchDomains = [""]
        dns.allowFailover = false
        settings.dnsSettings = dns
        return settings
    }
}
