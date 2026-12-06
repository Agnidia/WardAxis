//
//  DNSQueryAdmission.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The rule that decides whether a query is forwarded at all, checked before the parser
/// runs. A refusal drops the query and leaves the flow open.
public enum DNSQueryAdmission {
    /// Accepts only the resolver port. `nil` is an endpoint that has no port, as a Bonjour
    /// service name has: it is refused too.
    public static func destination(port: UInt16?) throws(DNSExchangeRejection) {
        guard port == DNSProxyLimits.resolverPort else {
            throw .destinationNotDNS
        }
    }
    
    /// Accepts a query that is at most ``DNSProxyLimits/maximumQueryLength`` bytes.
    public static func size(_ length: Int) throws(DNSExchangeRejection) {
        guard length <= DNSProxyLimits.maximumQueryLength else {
            throw .queryTooLarge
        }
    }
    
    /// Destination, then size, then ``DNSExchangeCheck/query(_:)``: the cheap rules run first so
    /// a refused query is never parsed.
    public static func query(_ wire: [UInt8], destinationPort: UInt16?) throws(DNSExchangeRejection) -> DNSAdmittedQuery {
        try destination(port: destinationPort)
        try size(wire.count)
        return try DNSExchangeCheck.query(wire)
    }
}
