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
    
    /// A message that parses also goes through the response checks against its own question,
    /// so the answer-shape walk (``DNSAnswerShape``) meets the same hostile bytes as the parser.
    /// Only the parse result is returned; the checks must not trap, and nothing else shows.
    public static func parse(_ bytes: [UInt8]) -> Result<DNSMessage, DNSParseError> {
        let result = Result { () throws(DNSParseError) in try DNSMessage(wire: bytes) }
        if case .success(let message) = result, let question = message.question {
            _ = try? DNSExchangeCheck.responseIdentity(bytes)
            _ = try? DNSExchangeCheck.response(bytes, to: DNSQueryIdentity(id: message.header.id, question: question))
        }
        return result
    }
}
