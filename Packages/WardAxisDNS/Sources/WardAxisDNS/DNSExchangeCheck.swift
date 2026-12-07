//
//  DNSExchangeCheck.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Why a message is not part of a valid exchange. Every case is safe to log: it
/// names the rule, never a name, an address or a byte from the message.
public enum DNSExchangeRejection: Error, Sendable, Equatable {
    /// The parser refused the message.
    case malformed(DNSParseError)
    /// A query has the response flag set.
    case notAQuery
    /// A response has the response flag clear.
    case notAResponse
    /// A message has no question: a query without one asks nothing, and a
    /// response without one cannot be tied to its query.
    case noQuestion
    /// The response carries another ID than its query.
    case idMismatch
    /// The response repeats another question than its query asked.
    case questionMismatch
    /// An A or AAAA response holds an answer record that is not of the question's class, or
    /// is neither of the asked type nor an alias, DNAME or signature on the question's alias
    /// chain, or holds more than ``DNSProxyLimits/maximumAliases`` DNAME records.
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

/// A query that passed every admission rule, with the one parse the proxy works from.
///
/// Only ``DNSExchangeCheck/query(_:)`` makes one, so a holder knows the message is a
/// standard query (opcode 0) of class IN with exactly one question, and that ``identity``
/// comes from that same parse: the name policy decides on and the name a response must
/// repeat cannot disagree.
public struct DNSAdmittedQuery: Sendable, Equatable {
    public let message: DNSMessage
    public let identity: DNSQueryIdentity
}

/// A response that answers a query: same ID, same question, an answer section that fits an
/// A or AAAA question, and bytes that parse to exactly this message. Only ``DNSExchangeCheck/response(_:to:)`` and
/// ``DNSOpenQueryTable/answer(_:)`` make one, so the cache, which keeps the bytes and
/// reads the message, can never be handed a pair that disagrees.
public struct DNSCheckedResponse: Sendable, Equatable {
    public let wire: [UInt8]
    public let message: DNSMessage
    
    /// The response with every non-OPT TTL lowered to at most ``DNSCacheLimits/maximumTTL``,
    /// so a fresh answer reaches the client no longer-lived than a cached one. A resolver
    /// chooses the TTLs; the proxy does not let one pin a name for a day.
    public func cappingTTLs() -> DNSCheckedResponse {
        let limit = DNSCacheLimits.maximumTTL
        var patched = wire
        var changed = false
        for offset in message.ttlOffsets where offset + 4 <= wire.count {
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
/// A stream that holds many open queries parses a response here, outside any lock, and
/// then matches the identity against the open queries under the lock. The parse and the
/// bytes stay with the identity, so a match yields a ``DNSCheckedResponse`` without
/// parsing again.
public struct DNSResponseIdentity: Sendable, Equatable {
    let wire: [UInt8]
    let message: DNSMessage
    
    public var id: UInt16 {
        message.header.id
    }
    
    public var question: DNSQuestion? {
        message.question
    }
    
    /// The index of the query this response answers, the first that matches: the ID, then
    /// the question, then the shape of an A or AAAA answer (``DNSAnswerShape``). The shape
    /// comes last, so a spoofed message with a wrong ID or question is refused as that and
    /// the check runs once per response, not once per candidate. A match requires a
    /// byte-identical question, so the shape checked against the response's own question is
    /// the shape checked against the query.
    public func match(among queries: [DNSQueryIdentity]) throws(DNSExchangeRejection) -> Int {
        let index = try matchQuestion(among: queries)
        try DNSAnswerShape.validate(message)
        return index
    }
    
    /// The index of the query with this ID and question, the first that matches. A
    /// stream's table uses it to tell a response that answers nothing from one that
    /// answers a query with an answer that does not fit.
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
/// Trust boundary TB10: a query comes from any local process and a response comes
/// from the path to a resolver, so both are hostile. A message that does not parse
/// is dropped, and so is a response that is not the answer to the query the proxy
/// sent. The ID and the question must both match, so a spoofed or replayed
/// datagram that carries only a guessed ID is dropped. The answer section of an A or AAAA
/// response must also fit the question (``DNSAnswerShape``): it holds the asked type,
/// the aliases on its chain and the DNAME and signatures that cover it, nothing else.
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
        guard message.header.opcode == 0 else {
            throw .unsupportedOpcode
        }
        guard question.recordClass == .internet else {
            throw .unsupportedClass
        }
        return DNSAdmittedQuery(message: message, identity: DNSQueryIdentity(id: message.header.id, question: question))
    }
    
    /// Accepts a response only when it answers `query`: same ID, same question, and for
    /// an A or AAAA question an answer section that fits it. A wrong ID or question is
    /// refused as that, before the answers are read.
    ///
    /// The question must match byte for byte. A resolver echoes the question as
    /// sent (RFC 1035 §4.1.1), and a client that randomizes the case of a name
    /// (DNS 0x20) relies on that echo.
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
    /// The shape of an A or AAAA answer is not checked here: a message with a wrong ID or
    /// question is not an answer to anything, and it must be refused as that, whatever it holds.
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
