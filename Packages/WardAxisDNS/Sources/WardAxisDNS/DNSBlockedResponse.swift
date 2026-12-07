//
//  DNSBlockedResponse.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The answers a DNS proxy builds itself: NXDOMAIN for a query that policy denies (ADR 0033),
/// and SERVFAIL for a query whose resolver answer did not fit its question.
///
/// Trust boundary: TB10. The bytes go back to the process that asked, so the encoder
/// builds them from the parsed query and never copies a raw byte of it: the question is
/// re-emitted uncompressed from its labels, the flags are set one by one, and the size
/// is bounded by the question name (at most 255 bytes) plus fixed parts.
///
/// The answer is NXDOMAIN with no SOA record, so no resolver in front of the client keeps
/// a negative cache entry for the name (RFC 2308 caches only with an SOA).
public enum DNSBlockedResponse {
    /// RCODE 3, "Non-Existent Domain".
    static let nameErrorCode: UInt16 = 3
    /// RCODE 2, "Server Failure".
    static let serverFailureCode: UInt16 = 2
    /// The UDP payload size the proxy states in an OPT record. 1232 is the size that avoids
    /// IP fragmentation on a path with the IPv6 minimum MTU (DNS Flag Day 2020).
    public static let advertisedUDPPayloadSize: UInt16 = 1232
    /// RFC 8914 option code and info code.
    static let extendedErrorOptionCode: UInt16 = 15
    static let blockedInfoCode: UInt16 = 15
    
    /// The ID, the RD and CD flags and the question are the query's; QR and RA are set, AA and
    /// AD are not. CD is copied because a validating client sets it and reads it back
    /// (RFC 4035 §3.2.2). When the query carries an OPT record, the answer carries one too,
    /// with the DO bit of the query and an Extended DNS Error "Blocked" (15) with no text, so
    /// a client can tell a policy block from a name that does not exist.
    ///
    /// An admitted query is already a standard query with one question, so there is no case
    /// left in which it cannot be answered.
    public static func nxdomain(answering admitted: DNSAdmittedQuery) -> [UInt8] {
        build(answering: admitted, code: nameErrorCode, extendedError: true)
    }
    
    /// SERVFAIL for a query whose resolver answer was refused (``DNSExchangeRejection/unexpectedAnswer``).
    /// The same bytes as ``nxdomain(answering:)`` except RCODE 2 and no Extended DNS Error:
    /// the failure is the resolver's, not a policy block, so a client must not read it as one
    /// and may try another resolver. An OPT record still echoes the query's DO bit.
    public static func servfail(answering admitted: DNSAdmittedQuery) -> [UInt8] {
        build(answering: admitted, code: serverFailureCode, extendedError: false)
    }
    
    private static func build(answering admitted: DNSAdmittedQuery, code: UInt16, extendedError: Bool) -> [UInt8] {
        let query = admitted.message
        let question = admitted.identity.question
        let flags: UInt16 = 0x8000
            | (query.header.recursionDesired ? 0x0100 : 0)
            | (query.header.checkingDisabled ? 0x0010 : 0)
            | 0x0080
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
            appendOPT(dnssecOK: opt.ttl & 0x8000 != 0, extendedError: extendedError, to: &wire)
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
        append(dnssecOK ? 0x8000 : 0, to: &wire)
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
