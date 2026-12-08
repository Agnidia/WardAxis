//
//  DNSWireBits.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The single-bit fields of the DNS header flags word (RFC 1035 §4.1.1, RFC 4035 §3.2) and of
/// the OPT record's TTL field (RFC 6891 §6.1.3), named once so the parser and the response
/// builder cannot read and write different bits.
enum DNSWireBits {
    /// QR: the message is a response.
    static let response: UInt16 = 0x8000
    /// AA: the answer is authoritative.
    static let authoritative: UInt16 = 0x0400
    /// TC: the message was truncated.
    static let truncated: UInt16 = 0x0200
    /// RD: the requester asks for recursion.
    static let recursionDesired: UInt16 = 0x0100
    /// RA: the responder offers recursion.
    static let recursionAvailable: UInt16 = 0x0080
    /// AD: the data was validated.
    static let authenticData: UInt16 = 0x0020
    /// CD: the requester turned validation off.
    static let checkingDisabled: UInt16 = 0x0010
    
    /// DO in the low 16 bits of the OPT TTL: the requester takes DNSSEC records.
    static let dnssecOKFlag: UInt16 = 0x8000
    /// ``dnssecOKFlag`` as a mask over the whole 32-bit OPT TTL.
    static let dnssecOK = UInt32(dnssecOKFlag)
}
