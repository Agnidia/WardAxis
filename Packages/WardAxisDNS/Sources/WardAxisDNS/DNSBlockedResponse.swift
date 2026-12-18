//
//  DNSBlockedResponse.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The answers a DNS proxy builds itself: NXDOMAIN for a policy block (ADR 0033), SERVFAIL
/// for a resolver answer that does not fit its question.
///
/// Trust boundary: TB10. The bytes go back to the process that asked, so they are built from
/// the parsed query, never copied: the question is re-emitted from its labels and the size is
/// bounded by the 255-byte name. The NXDOMAIN carries no SOA, so no resolver caches the
/// negative answer (RFC 2308).
public enum DNSBlockedResponse {
    /// The RCODEs as the low bits of the flag word.
    static let nameErrorCode = UInt16(DNSHeader.nameErrorCode)
    static let serverFailureCode = UInt16(DNSHeader.serverFailureCode)
    /// The UDP payload size the proxy states in an OPT record. 1232 is the size that avoids
    /// IP fragmentation on a path with the IPv6 minimum MTU (DNS Flag Day 2020).
    public static let advertisedUDPPayloadSize: UInt16 = 1232
    /// RFC 8914 option code and info code.
    static let extendedErrorOptionCode: UInt16 = 15
    static let blockedInfoCode: UInt16 = 15
    
    /// Echoes the ID, RD and CD and the question. With an OPT in the query, adds an OPT with the
    /// DO bit and Extended DNS Error 15, so a client can tell a policy block from a missing name.
    public static func nxdomain(answering admitted: DNSAdmittedQuery) -> [UInt8] {
        build(answering: admitted, code: nameErrorCode, extendedError: true)
    }
    
    /// As ``nxdomain(answering:)`` but RCODE 2 and no Extended DNS Error: the resolver failed,
    /// not policy, so the client may try another resolver. OPT still echoes the DO bit.
    public static func servfail(answering admitted: DNSAdmittedQuery) -> [UInt8] {
        build(answering: admitted, code: serverFailureCode, extendedError: false)
    }
    
    private static func build(answering admitted: DNSAdmittedQuery, code: UInt16, extendedError: Bool) -> [UInt8] {
        let query = admitted.message
        let question = admitted.identity.question
        let flags: UInt16 = DNSWireBits.response
            | (query.header.recursionDesired ? DNSWireBits.recursionDesired : 0)
            | (query.header.checkingDisabled ? DNSWireBits.checkingDisabled : 0)
            | DNSWireBits.recursionAvailable
            | code
        let optPresent = query.opt != nil
        var wire: [UInt8] = []
        wire.reserveCapacity(DNSLimits.headerLength + DNSLimits.maximumNameLength + 4 + 17)
        append(query.header.id, to: &wire)
        append(flags, to: &wire)
        append(1, to: &wire)
        append(0, to: &wire)
        append(0, to: &wire)
        append(optPresent ? 1 : 0, to: &wire)
        for label in question.name.labels {
            wire.append(UInt8(label.count))
            wire.append(contentsOf: label)
        }
        wire.append(0)
        append(question.type.rawValue, to: &wire)
        append(question.recordClass.rawValue, to: &wire)
        if let opt = query.opt {
            appendOPT(dnssecOK: opt.ttl & DNSWireBits.dnssecOK != 0, extendedError: extendedError, to: &wire)
        }
        return wire
    }
    
    private static func appendOPT(dnssecOK: Bool, extendedError: Bool, to wire: inout [UInt8]) {
        wire.append(0)
        append(DNSRecordType.opt.rawValue, to: &wire)
        append(advertisedUDPPayloadSize, to: &wire)
        // Extended RCODE 0, version 0, then the flags: only DO is ever set.
        wire.append(0)
        wire.append(0)
        append(dnssecOK ? DNSWireBits.dnssecOKFlag : 0, to: &wire)
        guard extendedError else {
            append(0, to: &wire)
            return
        }
        // One option: code, length 2, info code.
        append(6, to: &wire)
        append(extendedErrorOptionCode, to: &wire)
        append(2, to: &wire)
        append(blockedInfoCode, to: &wire)
    }
    
    private static func append(_ value: UInt16, to wire: inout [UInt8]) {
        wire.append(UInt8(value >> 8))
        wire.append(UInt8(value & 0xFF))
    }
}
