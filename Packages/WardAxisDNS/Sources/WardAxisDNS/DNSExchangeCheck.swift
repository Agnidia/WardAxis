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

/// What a response says about itself: its ID and its question, parsed once.
///
/// A stream that holds many open queries parses a response here, outside any lock, and
/// then matches the identity against the open queries under the lock.
public struct DNSResponseIdentity: Sendable, Equatable {
    public let id: UInt16
    public let question: DNSQuestion?
    
    /// The index of the query this response answers, the first that matches.
    public func match(among queries: [DNSQueryIdentity]) throws(DNSExchangeRejection) -> Int {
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
/// datagram that carries only a guessed ID is dropped.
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
    
    /// Accepts a response only when it answers `query`: same ID, same question.
    ///
    /// The question must match byte for byte. A resolver echoes the question as
    /// sent (RFC 1035 §4.1.1), and a client that randomizes the case of a name
    /// (DNS 0x20) relies on that echo.
    public static func response(_ wire: [UInt8], to query: DNSQueryIdentity) throws(DNSExchangeRejection) {
        _ = try response(wire, among: [query])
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
        return DNSResponseIdentity(id: message.header.id, question: message.question)
    }
    
    private static func parse(_ wire: [UInt8]) throws(DNSExchangeRejection) -> DNSMessage {
        do {
            return try DNSMessage(wire: wire)
        } catch {
            throw .malformed(error)
        }
    }
}
