//
//  DNSExchangeCheck.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Why a message is not part of a valid exchange. Every case is safe to log: it
/// names the rule, never a name, an address or a byte from the message.
public enum DNSExchangeRejection: Error, Sendable, Equatable {
    case malformed(DNSParseError)
    /// A query has the response flag set.
    case notAQuery
    /// A response has the response flag clear.
    case notAResponse
    /// A message has no question: a query without one asks nothing, and a
    /// response without one cannot be tied to its query.
    case noQuestion
    case idMismatch
    case questionMismatch
    /// An A or AAAA answer holds a record that does not fit its question (``DNSAnswerShape``).
    case unexpectedAnswer
    /// A query is longer than ``DNSProxyLimits/maximumQueryLength``.
    case queryTooLarge
    /// A query is addressed to a port other than ``DNSProxyLimits/resolverPort``.
    case destinationNotDNS
    /// A query has an opcode other than 0 (a standard query). Policy has no rule for
    /// NOTIFY, UPDATE or a status request, so none is forwarded.
    case unsupportedOpcode
    /// A query has a class other than IN. Only the internet class has a host name.
    case unsupportedClass
    
    /// A fixed name per case for a `.public` log line.
    public var logName: String {
        switch self {
        case .malformed(let error): "malformed.\(error)"
        case .notAQuery: "notAQuery"
        case .notAResponse: "notAResponse"
        case .noQuestion: "noQuestion"
        case .idMismatch: "idMismatch"
        case .questionMismatch: "questionMismatch"
        case .unexpectedAnswer: "unexpectedAnswer"
        case .queryTooLarge: "queryTooLarge"
        case .destinationNotDNS: "destinationNotDNS"
        case .unsupportedOpcode: "unsupportedOpcode"
        case .unsupportedClass: "unsupportedClass"
        }
    }
}

/// What a response must repeat from its query: the ID and the one question.
public struct DNSQueryIdentity: Sendable, Equatable {
    public let id: UInt16
    public let question: DNSQuestion
}

/// A query that passed every admission rule. Only ``DNSExchangeCheck/query(_:)`` makes one,
/// so ``identity`` and the policy decision come from the same parse and cannot disagree.
public struct DNSAdmittedQuery: Sendable, Equatable {
    public let message: DNSMessage
    public let identity: DNSQueryIdentity
}

/// A response that answers a query: same ID, same question, answers that fit an A or AAAA
/// question, and bytes that parse to exactly this message. Only ``DNSExchangeCheck/response(_:to:)``
/// and ``DNSOpenQueryTable/answer(_:)`` make one, so the cache, which keeps the bytes and
/// reads the message, can never be handed a pair that disagrees.
public struct DNSCheckedResponse: Sendable, Equatable {
    public let wire: [UInt8]
    public let message: DNSMessage
    
    /// The response with every non-OPT TTL lowered to at most ``DNSProxyLimits/maximumTTL``,
    /// so a fresh answer reaches the client no longer-lived than a cached one. A resolver
    /// chooses the TTLs; the proxy does not let one pin a name for a day.
    public func cappingTTLs() -> DNSCheckedResponse {
        let limit = DNSProxyLimits.maximumTTL
        var patched = wire
        var changed = false
        for offset in message.ttlOffsets where offset + DNSLimits.ttlLength <= wire.count {
            if patched.readTTL(at: offset) > limit {
                patched.writeTTL(limit, at: offset)
                changed = true
            }
        }
        guard changed else {
            return self
        }
        return DNSCheckedResponse(wire: patched, message: message.cappingTTLs(at: limit))
    }
}

extension [UInt8] {
    /// The 32-bit big-endian TTL field at `offset`; the caller has checked the bounds.
    func readTTL(at offset: Int) -> UInt32 {
        UInt32(self[offset]) << 24 | UInt32(self[offset + 1]) << 16 | UInt32(self[offset + 2]) << 8 | UInt32(self[offset + 3])
    }
    
    /// Writes a TTL in place, the one rewrite both a cache hit and a fresh answer get.
    mutating func writeTTL(_ value: UInt32, at offset: Int) {
        self[offset] = UInt8(value >> 24)
        self[offset + 1] = UInt8((value >> 16) & 0xFF)
        self[offset + 2] = UInt8((value >> 8) & 0xFF)
        self[offset + 3] = UInt8(value & 0xFF)
    }
}

/// What a response says about itself: its ID and its question, parsed once.
///
/// Parsed outside any lock, then matched under the lock. The parse stays with the identity,
/// so a match yields a ``DNSCheckedResponse`` without parsing again.
public struct DNSResponseIdentity: Sendable, Equatable {
    let wire: [UInt8]
    let message: DNSMessage
    
    public var id: UInt16 {
        message.header.id
    }
    
    public var question: DNSQuestion? {
        message.question
    }
    
    /// The index of the first query this response answers. ID, then question, then the
    /// answer shape: a spoof is refused as a spoof, and the shape is checked once.
    public func match(among queries: [DNSQueryIdentity]) throws(DNSExchangeRejection) -> Int {
        let index = try matchQuestion(among: queries)
        try DNSAnswerShape.validate(message)
        return index
    }
    
    /// The index of the first query with this ID and question; the answer shape is not checked.
    func matchQuestion(among queries: [DNSQueryIdentity]) throws(DNSExchangeRejection) -> Int {
        let sameID = queries.indices.filter { queries[$0].id == id }
        guard !sameID.isEmpty else {
            throw .idMismatch
        }
        guard let question else {
            throw .noQuestion
        }
        guard let index = sameID.first(where: { queries[$0].question == question }) else {
            throw .questionMismatch
        }
        return index
    }
}

/// The rules a DNS proxy applies to both ends of an exchange.
///
/// Trust boundary TB10: both ends are hostile. A response must match its query's ID and
/// question, so a guessed ID alone cannot inject an answer. See ``DNSAnswerShape``.
public enum DNSExchangeCheck {
    /// Accepts a query, strictly: it parses, is not a response, holds exactly one question,
    /// is a standard query (opcode 0) and has class IN. Policy has no rule for NOTIFY, UPDATE
    /// or a status request, and only the internet class has a host name, so none of those is
    /// forwarded. The result carries the parsed message, so a relay decides, answers and
    /// matches responses on the one parse that was checked.
    public static func query(_ wire: [UInt8]) throws(DNSExchangeRejection) -> DNSAdmittedQuery {
        let message = try parse(wire)
        guard !message.header.isResponse else {
            throw .notAQuery
        }
        guard let question = message.question else {
            throw .noQuestion
        }
        guard message.header.opcode == DNSHeader.standardQueryOpcode else {
            throw .unsupportedOpcode
        }
        guard question.recordClass == .internet else {
            throw .unsupportedClass
        }
        return DNSAdmittedQuery(message: message, identity: DNSQueryIdentity(id: message.header.id, question: question))
    }
    
    /// Accepts a response only when it answers `query`: same ID, same question, and for an
    /// A or AAAA question, answers that fit it. The question matches byte for byte, since a
    /// DNS 0x20 client relies on the resolver echoing the case it sent (RFC 1035 §4.1.1).
    @discardableResult
    public static func response(_ wire: [UInt8], to query: DNSQueryIdentity) throws(DNSExchangeRejection) -> DNSCheckedResponse {
        let identity = try responseIdentity(wire)
        _ = try identity.match(among: [query])
        return DNSCheckedResponse(wire: wire, message: identity.message)
    }
    
    /// Accepts a response that answers one of the queries still open on a stream and
    /// returns the index of that query. One parse serves all candidates, so a stream
    /// that holds many open queries does not multiply the work.
    public static func response(_ wire: [UInt8], among queries: [DNSQueryIdentity]) throws(DNSExchangeRejection) -> Int {
        try responseIdentity(wire).match(among: queries)
    }
    
    /// Parses a response into its identity, or refuses a message that is not a response.
    public static func responseIdentity(_ wire: [UInt8]) throws(DNSExchangeRejection) -> DNSResponseIdentity {
        let message = try parse(wire)
        guard message.header.isResponse else {
            throw .notAResponse
        }
        return DNSResponseIdentity(wire: wire, message: message)
    }
    
    private static func parse(_ wire: [UInt8]) throws(DNSExchangeRejection) -> DNSMessage {
        do {
            return try DNSMessage(wire: wire)
        } catch {
            throw .malformed(error)
        }
    }
}
