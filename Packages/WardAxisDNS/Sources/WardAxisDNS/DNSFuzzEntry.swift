//
//  DNSFuzzEntry.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The single entry point a fuzzing harness can call. A libFuzzer target can
/// call it from `LLVMFuzzerTestOneInput`; no harness is in the tree, and ADR 0031
/// gives the command. It is total: it never traps, and returns a message or one
/// payload-free error for any bytes.
public enum DNSFuzzEntry {
    /// Refuses an oversize buffer before the copy, so the allocation stays bounded.
    public static func parse(_ data: UnsafeRawBufferPointer) -> Result<DNSMessage, DNSParseError> {
        guard data.count <= DNSLimits.maximumMessageLength else {
            return .failure(.oversizeMessage)
        }
        return parse([UInt8](data))
    }
    
    /// A parsed message also runs the response checks against its own question, so the
    /// answer-shape walk meets the same hostile bytes. Only the parse result is returned.
    public static func parse(_ bytes: [UInt8]) -> Result<DNSMessage, DNSParseError> {
        let result = Result { () throws(DNSParseError) in try DNSMessage(wire: bytes) }
        if case .success(let message) = result, let question = message.question {
            _ = try? DNSExchangeCheck.responseIdentity(bytes)
            _ = try? DNSExchangeCheck.response(bytes, to: DNSQueryIdentity(id: message.header.id, question: question))
        }
        return result
    }
    
    /// The entry point for the tunnel's packet parser. Refuses an oversize buffer before the copy.
    /// A packet that parses also builds its reply and runs the DNS parser on its payload, so the
    /// header builder and the message parser meet the same hostile bytes.
    public static func parseTunnelPacket(_ data: UnsafeRawBufferPointer) -> Result<DNSTunnelQuery, DNSTunnelDatagramError> {
        guard data.count <= DNSTunnelLimits.mtu else {
            return .failure(.tooLarge)
        }
        return parseTunnelPacket([UInt8](data))
    }
    
    public static func parseTunnelPacket(_ bytes: [UInt8]) -> Result<DNSTunnelQuery, DNSTunnelDatagramError> {
        let result = Result { () throws(DNSTunnelDatagramError) in try DNSTunnelDatagram.parse(bytes) }
        if case .success(let query) = result {
            _ = DNSTunnelDatagram.reply(to: query, payload: query.payload)
            _ = parse(query.payload)
        }
        return result
    }
}
