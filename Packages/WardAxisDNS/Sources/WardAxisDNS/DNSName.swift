//
//  DNSName.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// A decoded domain name: raw label bytes, root implicit. The bytes are not case-folded or
/// validated; a matcher maps them to a canonical host name before it compares.
///
/// `==` is byte-exact, which is not DNS equality (RFC 4343). The type is not `Hashable`, so a
/// cache or rule table keys on the canonical host name, never on bytes that differ by case.
///
/// The labels sit in one flat buffer. Compression lets a 14 KB message hold about 2,000 names
/// that expand to one long name, so a buffer per label would multiply the cost.
public struct DNSName: Sendable, Equatable {
    /// Each label as its length octet followed by its bytes, without the root octet.
    private let encoded: [UInt8]
    
    fileprivate init(encoded: [UInt8]) {
        self.encoded = encoded
    }
    
    /// Builds a name from labels the caller already holds. The parser never calls it:
    /// it builds names with ``read(from:)``, which enforces the wire bounds.
    init(labels: [[UInt8]]) {
        var encoded: [UInt8] = []
        for label in labels {
            encoded.append(UInt8(label.count))
            encoded.append(contentsOf: label)
        }
        self.encoded = encoded
    }
    
    /// The labels in wire order, each 1 to 63 bytes. Empty for the root.
    /// Each call allocates a copy; prefer ``labelCount`` and ``isRoot`` for checks.
    public var labels: [[UInt8]] {
        var result: [[UInt8]] = []
        var index = 0
        while index < encoded.count {
            let end = index + 1 + Int(encoded[index])
            result.append(Array(encoded[index + 1..<end]))
            index = end
        }
        return result
    }
    
    /// The number of labels, 0 for the root.
    public var labelCount: Int {
        var count = 0
        var index = 0
        while index < encoded.count {
            index += 1 + Int(encoded[index])
            count += 1
        }
        return count
    }
    
    public var isRoot: Bool {
        encoded.isEmpty
    }
    
    /// Each label as its length octet followed by its bytes, without the root octet, as
    /// received. A cache writes these bytes back into a message that holds the first name.
    var wireLabels: [UInt8] {
        encoded
    }
    
    /// ``wireLabels`` with ASCII `A-Z` folded to lowercase (RFC 4343), the one canonical
    /// form two names that differ only by case share. Length octets are at most 63, below
    /// `A`, so folding the whole buffer cannot change one.
    var foldedWireLabels: [UInt8] {
        encoded.map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 }
    }
}

extension DNSName {
    /// Decodes the name at `reader.offset`. The reader stops after the root octet, or after
    /// the first compression pointer.
    ///
    /// No loop counter is needed: after each pointer the readable window ends at that
    /// pointer's offset, so pointer offsets strictly decrease and the walk ends.
    static func read(from reader: inout DNSWireReader) throws(DNSParseError) -> DNSName {
        let message = reader.bytes
        // One reservation per name, so a name never regrows while it is copied.
        var encoded: [UInt8] = []
        encoded.reserveCapacity(DNSLimits.maximumNameLength)
        var wireLength = 1
        var cursor = reader.offset
        var limit = message.count
        var resumeOffset: Int?
        var hops = 0
        
        while true {
            guard cursor < limit else {
                throw resumeOffset == nil ? .truncated : .forwardPointer
            }
            let first = message[cursor]
            switch first & 0xC0 {
            case 0x00:
                if first == 0 {
                    try reader.seek(to: resumeOffset ?? cursor + 1)
                    return DNSName(encoded: encoded)
                }
                // Top bits 00 cap the length at 63 (`maximumLabelLength`), so no check is needed.
                let length = Int(first)
                let end = cursor + 1 + length
                guard end <= limit else {
                    throw resumeOffset == nil ? .truncated : .forwardPointer
                }
                wireLength += 1 + length
                guard wireLength <= DNSLimits.maximumNameLength else {
                    throw .nameTooLong
                }
                encoded.append(contentsOf: message[cursor..<end])
                cursor = end
            case 0xC0:
                guard cursor + 2 <= limit else {
                    throw resumeOffset == nil ? .truncated : .forwardPointer
                }
                let target = Int(first & 0x3F) << 8 | Int(message[cursor + 1])
                guard target < cursor else {
                    throw .forwardPointer
                }
                guard target >= DNSLimits.headerLength else {
                    throw .invalidPointer
                }
                hops += 1
                guard hops <= DNSLimits.maximumPointerHops else {
                    throw .nameTooLong
                }
                if resumeOffset == nil {
                    resumeOffset = cursor + 2
                }
                limit = cursor
                cursor = target
            default:
                throw .reservedLabelType
            }
        }
    }
}
