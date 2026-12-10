//
//  DNSNetworkResolvers.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import WardAxisCore
import WardAxisDNS
import WardAxisPolicy

/// One resolver address as the platform reports it, before any check: raw bytes and a port.
public struct DNSNetworkResolverCandidate: Sendable, Equatable {
    /// 4 bytes for IPv4, 16 for IPv6; any other length is refused.
    public let address: [UInt8]
    public let port: UInt16
    
    public init(address: [UInt8], port: UInt16) {
        self.address = address
        self.port = port
    }
}

/// The upstream resolvers of the network, taken from what the platform reports (ADR 0040).
///
/// Trust boundary: the network hands the provider these addresses (DHCP, router advertisements),
/// so a hostile network chooses them. They are held to the bar a policy's resolver passes
/// (``DNSResolverEndpoint``): a canonical IP literal that is not unspecified, loopback,
/// link-local (which needs a zone), multicast or reserved. The tunnel's own addresses are refused
/// too: a resolver there would send a query back into the tunnel that carried it. The list is
/// bounded, so a network that offers many costs a query at most ``maximumCount`` addresses.
public enum DNSNetworkResolvers {
    /// The most resolvers kept. One query makes at most ``DNSProxyLimits/maximumAttempts`` tries,
    /// so a fourth address would never be reached.
    public static let maximumCount = 3
    
    /// The usable resolvers of `candidates`, in order, without duplicates. A candidate that fails
    /// any rule is skipped, never repaired.
    public static func select(
        from candidates: [DNSNetworkResolverCandidate],
        excluding tunnel: DNSTunnelAddresses = .standard
    ) -> [DNSResolverEndpoint] {
        var selected: [DNSResolverEndpoint] = []
        for candidate in candidates {
            guard selected.count < maximumCount else { break }
            guard !tunnel.isTunnelAddress(bytes: candidate.address),
                  let text = FieldRules.canonicalAddressText(candidate.address),
                  let endpoint = DNSResolverEndpoint(validating: text, port: Int(candidate.port)),
                  !selected.contains(endpoint)
            else {
                continue
            }
            selected.append(endpoint)
        }
        return selected
    }
}
