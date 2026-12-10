//
//  DNSResolverEndpoint.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// An upstream DNS resolver that a policy names: an IP literal and a port.
///
/// The address is never a host name, so the proxy cannot be steered to resolve its own
/// resolver. A reserved address is refused: no server answers at an unspecified, multicast,
/// broadcast or reserved-block address. A link-local address needs a zone to be reachable,
/// and zones are refused. A loopback address is refused because any unprivileged local
/// process could listen there and would then answer every application's lookups.
public struct DNSResolverEndpoint: Sendable, Hashable, Codable {
    /// A canonical IPv4 or IPv6 literal (``FieldRules/isCanonicalIPv4(_:)``,
    /// ``FieldRules/isCanonicalIPv6(_:)``): one address has one spelling.
    public let address: String
    
    /// Required: there is no default, so a resolver is never reached on an assumed port 53.
    public let port: Int
    
    public init(address: String, port: Int) {
        self.address = address
        self.port = port
    }
    
    /// The endpoint, or `nil` unless `address` and `port` pass every rule a policy's resolver
    /// passes. For a resolver that does not come from a policy, as one the network hands the
    /// provider, so it is held to the same bar.
    public init?(validating address: String, port: Int) {
        let candidate = DNSResolverEndpoint(address: address, port: port)
        guard (try? candidate.validate(at: "")) != nil else {
            return nil
        }
        self = candidate
    }
    
    func validate(at path: String) throws(SchemaViolation) {
        let parsed: FlowAddress.Value
        if FieldRules.isCanonicalIPv4(address) {
            guard let value = FlowAddress(reported: address)?.value else {
                throw SchemaViolation(at: path, CodingKeys.address, reason: .malformedAddress)
            }
            parsed = value
        } else if FieldRules.isCanonicalIPv6(address) {
            // An IPv4-mapped address parses as IPv4 (ADR 0018 D1): it must be written as IPv4.
            guard let value = FlowAddress(reported: address)?.value, case .ipv6 = value else {
                throw SchemaViolation(at: path, CodingKeys.address, reason: .malformedAddress)
            }
            parsed = value
        } else {
            throw SchemaViolation(at: path, CodingKeys.address, reason: .malformedAddress)
        }
        guard !Self.isReserved(parsed) else {
            throw SchemaViolation(at: path, CodingKeys.address, reason: .outOfRange)
        }
        guard FieldRules.isPort(port) else {
            throw SchemaViolation(at: path, CodingKeys.port, reason: .outOfRange)
        }
    }
    
    private static func isReserved(_ address: FlowAddress.Value) -> Bool {
        switch address {
        case .ipv4(let bits):
            // `0.0.0.0/8`, `127.0.0.0/8`, `169.254.0.0/16`, `224.0.0.0/4` and `240.0.0.0/4`, which
            // holds `255.255.255.255`.
            bits >> 24 == 0 || bits >> 24 == 127 || bits >> 16 == 0xA9FE || bits >> 28 >= 0xE
        case .ipv6(let bits):
            // `::`, `::1`, `fe80::/10` and `ff00::/8`.
            bits <= 1 || bits >> 118 == 0x3FA || bits >> 120 == 0xFF
        }
    }
}
