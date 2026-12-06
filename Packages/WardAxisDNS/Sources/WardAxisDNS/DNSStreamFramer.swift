//
//  DNSStreamFramer.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Why the framer refused a stream. The cases carry no payload, so one is safe to log.
public enum DNSFramingError: Error, Sendable, Equatable, CaseIterable {
    /// A length prefix of zero: no DNS message is empty (RFC 1035 §4.2.2).
    case zeroLength
    /// A length prefix above ``DNSLimits/maximumMessageLength``.
    case oversizeFrame
    /// An earlier error left the stream out of step; no later byte is trusted.
    case streamFailed
    
    /// A fixed name per case for a `.public` log line.
    public var logName: String {
        switch self {
        case .zeroLength: "framing.zeroLength"
        case .oversizeFrame: "framing.oversizeFrame"
        case .streamFailed: "framing.streamFailed"
        }
    }
}

/// Cuts a DNS-over-TCP byte stream into messages: each is a two-byte big-endian
/// length, then that many bytes (RFC 1035 §4.2.2).
///
/// Trust boundary TB10: the bytes come from any local process or from the path
/// to a resolver, and arrive in chunks of any size. The framer handles a message
/// split across chunks and several messages in one chunk. It copies a message
/// byte by byte as the bytes arrive and never grows a buffer past one message,
/// so memory stays below `DNSLimits.maximumMessageLength` plus the prefix, whatever
/// the chunk size or the order of the chunks. It does not parse a message; the
/// caller checks each frame with ``DNSExchangeCheck``.
///
/// Fail closed: after one error the stream has no known message boundary, so the
/// framer refuses every later chunk and the caller must close the connection.
public struct DNSStreamFramer: Sendable {
    /// The length prefix: two bytes.
    public static let prefixLength = 2
    
    private var prefix: [UInt8] = []
    private var expected: Int?
    private var body: [UInt8] = []
    private var failed = false
    
    public init() {}
    
    /// Bytes held for a message that is not complete yet. Never above
    /// ``DNSLimits/maximumMessageLength`` plus the prefix.
    public var bufferedLength: Int {
        prefix.count + body.count
    }
    
    /// Adds `chunk` and returns every message it completes, in order.
    public mutating func push(_ chunk: some Collection<UInt8>) throws(DNSFramingError) -> [[UInt8]] {
        guard !failed else {
            throw .streamFailed
        }
        var frames: [[UInt8]] = []
        var index = chunk.startIndex
        while index != chunk.endIndex {
            if let length = expected {
                // Take only what this message still needs, so a chunk never grows the buffer past it.
                let take = min(length - body.count, chunk.distance(from: index, to: chunk.endIndex))
                let end = chunk.index(index, offsetBy: take)
                body.append(contentsOf: chunk[index..<end])
                index = end
                if body.count == length {
                    frames.append(body)
                    body = []
                    expected = nil
                }
            } else {
                prefix.append(chunk[index])
                index = chunk.index(after: index)
                if prefix.count == Self.prefixLength {
                    let length = Int(prefix[0]) << 8 | Int(prefix[1])
                    prefix = []
                    guard length > 0 else {
                        failed = true
                        throw .zeroLength
                    }
                    guard length <= DNSLimits.maximumMessageLength else {
                        failed = true
                        throw .oversizeFrame
                    }
                    expected = length
                    body.reserveCapacity(length)
                }
            }
        }
        return frames
    }
    
    /// The message with its length prefix, or `nil` for an empty or oversize
    /// message: the sender never writes a frame the receiver would refuse.
    public static func frame(_ message: [UInt8]) -> [UInt8]? {
        guard !message.isEmpty, message.count <= DNSLimits.maximumMessageLength else {
            return nil
        }
        return [UInt8(message.count >> 8), UInt8(message.count & 0xFF)] + message
    }
}
