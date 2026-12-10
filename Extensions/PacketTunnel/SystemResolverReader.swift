//
//  SystemResolverReader.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisDNSPolicy

/// Reads the DNS servers the system uses on the underlying network, through libresolv
/// (`res_ninit`, `res_getservers`, `res_ndestroy`), so the tunnel forwards what the system would have sent there.
///
/// Trust boundary: the network. DHCP and router advertisements choose these addresses, so the
/// result is only raw candidates: ``DNSNetworkResolvers`` refuses everything a policy's resolver
/// would be refused for, and the tunnel's own addresses.
enum SystemResolverReader {
    /// More than the three a resolver state holds, so a change of that bound loses none.
    private static let capacity = 8
    
    /// Empty when the system reports no server or libresolv cannot initialize.
    static func read() -> [DNSNetworkResolverCandidate] {
        let state = UnsafeMutablePointer<__res_9_state>.allocate(capacity: 1)
        state.initialize(to: __res_9_state())
        // `res_ndestroy` also frees what `res_ninit` allocated (the extended state), which
        // `res_nclose` leaves; it is safe on a state whose initialization failed.
        defer {
            res_9_ndestroy(state)
            state.deallocate()
        }
        guard res_9_ninit(state) == 0 else {
            return []
        }
        var found = [res_9_sockaddr_union](repeating: res_9_sockaddr_union(), count: capacity)
        let count = min(Int(res_9_getservers(state, &found, Int32(capacity))), capacity)
        return found.prefix(max(0, count)).compactMap(candidate)
    }
    
    /// `nil` for a family that is neither IPv4 nor IPv6.
    private static func candidate(_ server: res_9_sockaddr_union) -> DNSNetworkResolverCandidate? {
        switch Int32(server.sin.sin_family) {
        case AF_INET:
            let address = withUnsafeBytes(of: server.sin.sin_addr) { Array($0) }
            return DNSNetworkResolverCandidate(address: address, port: UInt16(bigEndian: server.sin.sin_port))
        case AF_INET6:
            let address = withUnsafeBytes(of: server.sin6.sin6_addr) { Array($0) }
            return DNSNetworkResolverCandidate(address: address, port: UInt16(bigEndian: server.sin6.sin6_port))
        default:
            return nil
        }
    }
}
