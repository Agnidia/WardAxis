//
//  DNSWireReader.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// A bounds-checked cursor over one message. Every read checks the bytes left
/// by subtraction first, so no offset arithmetic overflows or reads past the end.
struct DNSWireReader {
    let bytes: [UInt8]
    private(set) var offset = 0
    
    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }
    
    var remaining: Int {
        bytes.count - offset
    }
    
    mutating func readUInt16() throws(DNSParseError) -> UInt16 {
        try readBigEndian()
    }
    
    mutating func readUInt32() throws(DNSParseError) -> UInt32 {
        try readBigEndian()
    }
    
    mutating func readUInt128() throws(DNSParseError) -> UInt128 {
        try readBigEndian()
    }
    
    mutating func readBytes(count: Int) throws(DNSParseError) -> [UInt8] {
        guard count >= 0, count <= remaining else {
            throw .truncated
        }
        let value = Array(bytes[offset..<offset + count])
        offset += count
        return value
    }
    
    /// Moves the cursor to an absolute offset inside the message.
    mutating func seek(to newOffset: Int) throws(DNSParseError) {
        guard newOffset >= 0, newOffset <= bytes.count else {
            throw .truncated
        }
        offset = newOffset
    }
    
    private mutating func readBigEndian<Value: FixedWidthInteger & UnsignedInteger>() throws(DNSParseError) -> Value {
        let width = Value.bitWidth / 8
        guard remaining >= width else {
            throw .truncated
        }
        var value: Value = 0
        for index in offset..<offset + width {
            value = value << 8 | Value(bytes[index])
        }
        offset += width
        return value
    }
}
