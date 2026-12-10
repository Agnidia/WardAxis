//
//  DNSTunnelDatagram.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The size every packet of the tunnel stays within.
public enum DNSTunnelLimits {
    /// The MTU the provider sets. A packet over it did not come from a stack that obeys the
    /// interface, so it is dropped rather than parsed, and a reply is never longer.
    public static let mtu = 1500
}

public enum DNSTunnelIPFamily: Sendable, Equatable {
    case ipv4
    case ipv6
}

/// Why a packet is not a DNS query for the tunnel. Every case names a rule, never a byte of the
/// packet, so each is safe in a `.public` log line.
public enum DNSTunnelDatagramError: Error, Sendable, Equatable {
    case tooLarge
    case truncated
    case unsupportedVersion
    case badHeaderLength
    /// The IP total length, the IPv6 payload length or the UDP length disagrees with the buffer.
    case lengthMismatch
    /// An IPv4 fragment: the part holds no UDP header or only a piece of the message.
    case fragmented
    /// Not UDP directly after the IP header. An IPv6 extension header lands here too: none is
    /// followed, since a chain of them is the classic way to hide a header from a filter.
    case notUDP
    case headerChecksum
    case wrongDestination
    case wrongPort
    case udpChecksum
    /// A zero UDP checksum over IPv6, where it is not allowed (RFC 8200 §8.1).
    case missingUDPChecksum
    case emptyPayload
    
    /// A fixed name per case for a `.public` log line.
    public var logName: String {
        switch self {
        case .tooLarge: "tooLarge"
        case .truncated: "truncated"
        case .unsupportedVersion: "unsupportedVersion"
        case .badHeaderLength: "badHeaderLength"
        case .lengthMismatch: "lengthMismatch"
        case .fragmented: "fragmented"
        case .notUDP: "notUDP"
        case .headerChecksum: "headerChecksum"
        case .wrongDestination: "wrongDestination"
        case .wrongPort: "wrongPort"
        case .udpChecksum: "udpChecksum"
        case .missingUDPChecksum: "missingUDPChecksum"
        case .emptyPayload: "emptyPayload"
        }
    }
}

/// A DNS query as it arrived in the tunnel: who asked, and the message.
public struct DNSTunnelQuery: Sendable, Equatable {
    public let family: DNSTunnelIPFamily
    /// The requester: 4 or 16 bytes.
    public let source: [UInt8]
    /// The tunnel's DNS server, which the reply comes from.
    public let destination: [UInt8]
    public let sourcePort: UInt16
    /// The DNS message, a fresh array that starts at index 0, which the DNS parser requires.
    public let payload: [UInt8]
}

/// Reads and builds the IP and UDP headers of the DNS-only packet tunnel (ADR 0040).
///
/// Trust boundary: TB10. Every packet comes from any process on the device, so each rule here
/// fails closed with a typed, content-free error and no more of the buffer is read than the
/// headers say it holds. Accepted: a whole (unfragmented) IPv4 or IPv6 UDP datagram of at most
/// ``DNSTunnelLimits/mtu`` bytes, addressed to the tunnel's DNS server on port 53, whose IPv4
/// header checksum and UDP checksum verify. An IPv6 datagram must carry a UDP checksum; an IPv4
/// one may carry zero, which the stack sends only for a datagram it did not sum.
///
/// Nothing is copied before the checks pass, and no state is kept, so a malformed packet costs
/// one pass over at most 1,500 bytes.
public enum DNSTunnelDatagram {
    static let ipv4HeaderLength = 20
    static let ipv6HeaderLength = 40
    static let udpHeaderLength = 8
    static let protocolUDP: UInt8 = 17
    static let hopLimit: UInt8 = 64
    
    public static func parse(_ packet: [UInt8], server: DNSTunnelAddresses = .standard) throws(DNSTunnelDatagramError) -> DNSTunnelQuery {
        guard packet.count <= DNSTunnelLimits.mtu else {
            throw .tooLarge
        }
        guard let first = packet.first else {
            throw .truncated
        }
        switch first >> 4 {
        case 4:
            return try parseIPv4(packet, server: server)
        case 6:
            return try parseIPv6(packet, server: server)
        default:
            throw .unsupportedVersion
        }
    }
    
    /// The packet that carries `payload` back to the requester, or `nil` when it does not fit the
    /// MTU: the caller answers with something short, never with a fragment.
    public static func reply(to query: DNSTunnelQuery, payload: [UInt8]) -> [UInt8]? {
        let headerLength = query.family == .ipv4 ? ipv4HeaderLength : ipv6HeaderLength
        let udpLength = udpHeaderLength + payload.count
        guard headerLength + udpLength <= DNSTunnelLimits.mtu else {
            return nil
        }
        var packet: [UInt8] = []
        packet.reserveCapacity(headerLength + udpLength)
        switch query.family {
        case .ipv4:
            let total = headerLength + udpLength
            packet += [0x45, 0, UInt8(total >> 8), UInt8(total & 0xFF), 0, 0, 0x40, 0, hopLimit, protocolUDP, 0, 0]
            packet += query.destination
            packet += query.source
            let sum = checksum(packet, in: 0..<ipv4HeaderLength)
            packet[10] = UInt8(sum >> 8)
            packet[11] = UInt8(sum & 0xFF)
        case .ipv6:
            packet += [0x60, 0, 0, 0, UInt8(udpLength >> 8), UInt8(udpLength & 0xFF), protocolUDP, hopLimit]
            packet += query.destination
            packet += query.source
        }
        let udpStart = packet.count
        packet += [0, 53, UInt8(query.sourcePort >> 8), UInt8(query.sourcePort & 0xFF), UInt8(udpLength >> 8), UInt8(udpLength & 0xFF), 0, 0]
        packet += payload
        let pseudo = pseudoHeaderSum(source: query.destination, destination: query.source, udpLength: udpLength)
        var sum = checksum(packet, in: udpStart..<packet.count, seed: pseudo)
        // A computed zero is sent as all ones: zero means "no checksum" (RFC 768).
        if sum == 0 {
            sum = 0xFFFF
        }
        packet[udpStart + 6] = UInt8(sum >> 8)
        packet[udpStart + 7] = UInt8(sum & 0xFF)
        return packet
    }
    
    // MARK: - IPv4
    
    private static func parseIPv4(_ packet: [UInt8], server: DNSTunnelAddresses) throws(DNSTunnelDatagramError) -> DNSTunnelQuery {
        guard packet.count >= ipv4HeaderLength else {
            throw .truncated
        }
        let headerLength = Int(packet[0] & 0x0F) * 4
        guard headerLength >= ipv4HeaderLength, headerLength <= packet.count else {
            throw .badHeaderLength
        }
        guard Int(packet[2]) << 8 | Int(packet[3]) == packet.count else {
            throw .lengthMismatch
        }
        // The more-fragments flag and the fragment offset; the don't-fragment bit is allowed.
        guard (Int(packet[6]) << 8 | Int(packet[7])) & 0x3FFF == 0 else {
            throw .fragmented
        }
        guard packet[9] == protocolUDP else {
            throw .notUDP
        }
        guard checksum(packet, in: 0..<headerLength) == 0 else {
            throw .headerChecksum
        }
        let source = Array(packet[12..<16])
        let destination = Array(packet[16..<20])
        guard destination == server.ipv4Server else {
            throw .wrongDestination
        }
        return try parseUDP(packet, at: headerLength, family: .ipv4, source: source, destination: destination)
    }
    
    // MARK: - IPv6
    
    private static func parseIPv6(_ packet: [UInt8], server: DNSTunnelAddresses) throws(DNSTunnelDatagramError) -> DNSTunnelQuery {
        guard packet.count >= ipv6HeaderLength else {
            throw .truncated
        }
        guard Int(packet[4]) << 8 | Int(packet[5]) == packet.count - ipv6HeaderLength else {
            throw .lengthMismatch
        }
        guard packet[6] == protocolUDP else {
            throw .notUDP
        }
        let source = Array(packet[8..<24])
        let destination = Array(packet[24..<40])
        guard destination == server.ipv6Server else {
            throw .wrongDestination
        }
        return try parseUDP(packet, at: ipv6HeaderLength, family: .ipv6, source: source, destination: destination)
    }
    
    // MARK: - UDP
    
    private static func parseUDP(
        _ packet: [UInt8],
        at start: Int,
        family: DNSTunnelIPFamily,
        source: [UInt8],
        destination: [UInt8]
    ) throws(DNSTunnelDatagramError) -> DNSTunnelQuery {
        let udpLength = packet.count - start
        guard udpLength >= udpHeaderLength else {
            throw .truncated
        }
        guard Int(packet[start + 4]) << 8 | Int(packet[start + 5]) == udpLength else {
            throw .lengthMismatch
        }
        guard Int(packet[start + 2]) << 8 | Int(packet[start + 3]) == Int(DNSProxyLimits.resolverPort) else {
            throw .wrongPort
        }
        let hasChecksum = packet[start + 6] != 0 || packet[start + 7] != 0
        if hasChecksum {
            let pseudo = pseudoHeaderSum(source: source, destination: destination, udpLength: udpLength)
            guard checksum(packet, in: start..<packet.count, seed: pseudo) == 0 else {
                throw .udpChecksum
            }
        } else if family == .ipv6 {
            throw .missingUDPChecksum
        }
        guard udpLength > udpHeaderLength else {
            throw .emptyPayload
        }
        return DNSTunnelQuery(
            family: family,
            source: source,
            destination: destination,
            sourcePort: UInt16(packet[start]) << 8 | UInt16(packet[start + 1]),
            payload: Array(packet[(start + udpHeaderLength)...])
        )
    }
    
    // MARK: - Checksum
    
    /// The sum of the pseudo header both IP versions put in front of the UDP checksum, not yet
    /// folded or complemented. The IPv4 form (RFC 768) and the IPv6 form (RFC 8200 §8.1) have the
    /// same sum: the addresses, the protocol, and the UDP length, in 16-bit words.
    private static func pseudoHeaderSum(source: [UInt8], destination: [UInt8], udpLength: Int) -> UInt32 {
        var sum = wordSum(source, in: 0..<source.count) + wordSum(destination, in: 0..<destination.count)
        sum += UInt32(protocolUDP)
        sum += UInt32(udpLength >> 16) + UInt32(udpLength & 0xFFFF)
        return sum
    }
    
    /// The ones' complement checksum of `bytes[range]`, `seed` included: `0` for a block whose own
    /// checksum field is correct, and the value to store for one whose field holds zero.
    private static func checksum(_ bytes: [UInt8], in range: Range<Int>, seed: UInt32 = 0) -> UInt16 {
        var sum = seed + wordSum(bytes, in: range)
        while sum > 0xFFFF {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum)
    }
    
    /// The sum of the 16-bit big-endian words of `bytes[range]`; an odd last byte is a word on its
    /// own, high byte first. At most 1,500 bytes, so it cannot overflow.
    private static func wordSum(_ bytes: [UInt8], in range: Range<Int>) -> UInt32 {
        var sum: UInt32 = 0
        var index = range.lowerBound
        while index + 1 < range.upperBound {
            sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
            index += 2
        }
        if index < range.upperBound {
            sum += UInt32(bytes[index]) << 8
        }
        return sum
    }
}
