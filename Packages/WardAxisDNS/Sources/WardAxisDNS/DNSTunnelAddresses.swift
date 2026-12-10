//
//  DNSTunnelAddresses.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The addresses of the packet tunnel's virtual network, the one place both the provider that
/// configures it and the parser that reads its packets take them from.
///
/// Trust boundary: TB10. The tunnel routes exactly one host, ``ipv4Server`` (and ``ipv6Server``),
/// to the provider, so a packet that names any other destination did not come from the routes
/// the provider set and is dropped by ``DNSTunnelDatagram``. The IPv4 pair is in 198.18.0.0/15
/// (RFC 2544, benchmarking), which is never routed on the internet. The IPv6 pair is an RFC 4193
/// unique local address. Its 40-bit global ID is the fixed ASCII text "warda", not the
/// pseudo-random value RFC 4193 recommends: the prefix exists only on the device, is never
/// advertised or routed, and so cannot collide with another site's network, which is what the
/// random ID prevents.
public struct DNSTunnelAddresses: Sendable, Equatable {
    /// The address of the tunnel interface: the source of every query the system sends.
    public let ipv4Interface: [UInt8]
    /// The DNS server the system is told to use, and the only destination routed into the tunnel.
    public let ipv4Server: [UInt8]
    public let ipv6Interface: [UInt8]
    public let ipv6Server: [UInt8]
    
    /// The canonical text of the four addresses, for the system's network settings and for a
    /// comparison with a configured resolver (a policy spells every address canonically).
    public let ipv4InterfaceText: String
    public let ipv4ServerText: String
    public let ipv6InterfaceText: String
    public let ipv6ServerText: String
    
    public static let standard = DNSTunnelAddresses(
        ipv4Interface: [198, 18, 0, 1],
        ipv4Server: [198, 18, 0, 2],
        ipv6Interface: [0xFD, 0x77, 0x61, 0x72, 0x64, 0x61, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0, 1],
        ipv6Server: [0xFD, 0x77, 0x61, 0x72, 0x64, 0x61, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0, 2],
        ipv4InterfaceText: "198.18.0.1",
        ipv4ServerText: "198.18.0.2",
        ipv6InterfaceText: "fd77:6172:6461:1::1",
        ipv6ServerText: "fd77:6172:6461:1::2"
    )
    
    /// `true` for the canonical text of any of the four addresses. A resolver at one of them would
    /// send a query back into the tunnel that carried it.
    public func isTunnelAddress(text: String) -> Bool {
        text == ipv4InterfaceText || text == ipv4ServerText || text == ipv6InterfaceText || text == ipv6ServerText
    }
    
    /// `true` for the address bytes of any of the four.
    public func isTunnelAddress(bytes: [UInt8]) -> Bool {
        bytes == ipv4Interface || bytes == ipv4Server || bytes == ipv6Interface || bytes == ipv6Server
    }
}
