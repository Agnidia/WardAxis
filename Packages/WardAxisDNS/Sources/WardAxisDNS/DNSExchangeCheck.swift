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
        }
    }
}

/// What a response must repeat from its query: the ID and the one question.
public struct DNSQueryIdentity: Sendable, Equatable {
    public let id: UInt16
    public let question: DNSQuestion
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

/// The rules a pass-through DNS proxy applies to both ends of an exchange.
///
/// Trust boundary TB10: a query comes from any local process and a response comes
/// from the path to a resolver, so both are hostile. A message that does not parse
/// is dropped, and so is a response that is not the answer to the query the proxy
/// sent. The ID and the question must both match, so a spoofed or replayed
/// datagram that carries only a guessed ID is dropped.
public enum DNSExchangeCheck {
    /// Accepts a query: it parses, is not a response and holds exactly one question.
    public static func query(_ wire: [UInt8]) throws(DNSExchangeRejection) -> DNSQueryIdentity {
        let message = try parse(wire)
        guard !message.header.isResponse else {
            throw .notAQuery
        }
        guard let question = message.question else {
            throw .noQuestion
        }
        return DNSQueryIdentity(id: message.header.id, question: question)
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
