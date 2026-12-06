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
    
    public static func parse(_ bytes: [UInt8]) -> Result<DNSMessage, DNSParseError> {
        Result { () throws(DNSParseError) in try DNSMessage(wire: bytes) }
    }
}
