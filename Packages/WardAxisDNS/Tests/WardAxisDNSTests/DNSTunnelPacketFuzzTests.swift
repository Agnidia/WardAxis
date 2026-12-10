//
//  DNSTunnelPacketFuzzTests.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
import WardAxisCoreSynthetic
@testable import WardAxisDNS

/// Seeded garbage and mutated valid packets through the tunnel's fuzz entry. A trap kills the
/// run; the checks catch a wrong result. Rerun with the seed to reproduce a failure.
@Suite("DNS tunnel packet fuzz")
struct DNSTunnelPacketFuzzTests {
    static let seed: UInt64 = 0x5EED0040
    static let iterations = 30_000
    
    private static let ipv4Packet = sealedIPv4(payload: DNSWireBuilder.header(qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name(["example", "com"]), type: .a))
    private static let ipv6Packet = sealedIPv6(payload: DNSWireBuilder.header(qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name(["example", "com"]), type: .aaaa))
    
    @Test
    func `Random buffers never crash and never yield an invalid query`() {
        var rng = SeededGenerator(seed: Self.seed)
        var violations: [String] = []
        
        for index in 0..<Self.iterations {
            let length = rng.next(below: index.isMultiple(of: 4) ? 70 : DNSTunnelLimits.mtu + 40)
            var bytes = (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
            // Half the buffers start as an IP header, so they get past the version check.
            if index.isMultiple(of: 2), !bytes.isEmpty {
                bytes[0] = index.isMultiple(of: 4) ? 0x45 : 0x60
            }
            if let problem = check(bytes) {
                violations.append("buffer \(index): \(problem)")
            }
        }
        
        #expect(violations.isEmpty, "seed \(Self.seed): \(violations.prefix(3))")
    }
    
    @Test
    func `Mutated valid packets never crash and every success holds the invariants`() {
        var rng = SeededGenerator(seed: Self.seed ^ 0xA5A5)
        var violations: [String] = []
        var successes = 0
        var failureKinds: Set<DNSTunnelDatagramError> = []
        
        for index in 0..<Self.iterations {
            var bytes = index.isMultiple(of: 2) ? Self.ipv4Packet : Self.ipv6Packet
            for _ in 0..<rng.next(below: 4) {
                mutate(&bytes, using: &rng)
            }
            if case .success = DNSFuzzEntry.parseTunnelPacket(bytes) {
                successes += 1
            } else if case .failure(let error) = DNSFuzzEntry.parseTunnelPacket(bytes) {
                failureKinds.insert(error)
            }
            if let problem = check(bytes) {
                violations.append("iteration \(index): \(problem)")
            }
        }
        
        #expect(violations.isEmpty, "seed \(Self.seed): \(violations.prefix(3))")
        // Zero mutations keep the valid packets in the stream, and the mutations must reach several drop rules.
        #expect(successes > 1000)
        #expect(failureKinds.count >= 6, "kinds reached: \(failureKinds)")
    }
    
    @Test
    func `Garbage with a valid frame and DNS-shaped payload reaches the DNS parser without a crash`() {
        var rng = SeededGenerator(seed: Self.seed ^ 0x5A5A)
        var reachedParser = 0
        
        for _ in 0..<5000 {
            let payload = (0..<(1 + rng.next(below: 200))).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
            for packet in [Self.sealedIPv4(payload: payload), Self.sealedIPv6(payload: payload)] {
                if case .success(let query) = DNSFuzzEntry.parseTunnelPacket(packet) {
                    reachedParser += 1
                    #expect(query.payload == payload)
                }
            }
        }
        
        #expect(reachedParser == 10_000)
    }
    
    @Test(arguments: [DNSTunnelLimits.mtu + 1, 4096, 65_535, 1_000_000])
    func `Oversize buffers are refused through both entry points`(count: Int) {
        let bytes = [UInt8](repeating: 0x45, count: count)
        
        #expect(DNSFuzzEntry.parseTunnelPacket(bytes) == .failure(.tooLarge))
        #expect(bytes.withUnsafeBytes { DNSFuzzEntry.parseTunnelPacket($0) } == .failure(.tooLarge))
    }
    
    @Test
    func `The buffer entry and the array entry agree`() {
        var rng = SeededGenerator(seed: Self.seed ^ 0xFF)
        
        for _ in 0..<2000 {
            var bytes = rng.next(below: 2) == 0 ? Self.ipv4Packet : Self.ipv6Packet
            mutate(&bytes, using: &rng)
            #expect(bytes.withUnsafeBytes { DNSFuzzEntry.parseTunnelPacket($0) } == DNSFuzzEntry.parseTunnelPacket(bytes))
        }
    }
    
    // MARK: - Checks
    
    private func check(_ bytes: [UInt8]) -> String? {
        let result = DNSFuzzEntry.parseTunnelPacket(bytes)
        guard case .success(let query) = result else {
            return nil
        }
        guard bytes.count <= DNSTunnelLimits.mtu else { return "accepted an oversize packet" }
        guard !query.payload.isEmpty, query.payload.startIndex == 0 else { return "payload empty or not rebased" }
        let addressLength = query.family == .ipv4 ? 4 : 16
        guard query.source.count == addressLength, query.destination.count == addressLength else { return "address length" }
        let expected = query.family == .ipv4 ? DNSTunnelAddresses.standard.ipv4Server : DNSTunnelAddresses.standard.ipv6Server
        guard query.destination == expected else { return "destination is not the tunnel server" }
        guard let reply = DNSTunnelDatagram.reply(to: query, payload: query.payload) else { return nil }
        guard reply.count <= DNSTunnelLimits.mtu else { return "reply over the MTU" }
        return nil
    }
    
    // MARK: - Mutation
    
    private func mutate(_ bytes: inout [UInt8], using rng: inout SeededGenerator) {
        switch rng.next(below: 6) {
        case 0 where !bytes.isEmpty:
            bytes[rng.next(below: bytes.count)] ^= 1 << UInt8(rng.next(below: 8))
        case 1 where !bytes.isEmpty:
            bytes[rng.next(below: bytes.count)] = UInt8(truncatingIfNeeded: rng.next())
        case 2 where !bytes.isEmpty:
            bytes.removeLast(rng.next(below: bytes.count))
        case 3:
            bytes.append(contentsOf: (0..<rng.next(below: 40)).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        case 4 where bytes.count > 12:
            // A header field that goes wrong while the checksums still verify.
            bytes[rng.next(below: 12)] = UInt8(truncatingIfNeeded: rng.next())
        default:
            break
        }
    }
    
    // MARK: - Packet seals
    
    /// An IPv4 packet to the tunnel's server with correct lengths and checksums, so the payload gets to the DNS parser.
    static func sealedIPv4(payload: [UInt8]) -> [UInt8] {
        let server = DNSTunnelAddresses.standard
        let udpLength = 8 + payload.count
        var udp: [UInt8] = [0xC0, 0x01, 0, 53, UInt8(udpLength >> 8), UInt8(udpLength & 0xFF), 0, 0] + payload
        var header: [UInt8] = [0x45, 0, UInt8((20 + udpLength) >> 8), UInt8((20 + udpLength) & 0xFF), 0, 0, 0x40, 0, 64, 17, 0, 0]
        header += server.ipv4Interface + server.ipv4Server
        let headerSum = sum(header)
        header[10] = UInt8(headerSum >> 8)
        header[11] = UInt8(headerSum & 0xFF)
        let udpSum = sum(server.ipv4Interface + server.ipv4Server + [0, 17, UInt8(udpLength >> 8), UInt8(udpLength & 0xFF)] + udp)
        udp[6] = UInt8((udpSum == 0 ? 0xFFFF : udpSum) >> 8)
        udp[7] = UInt8((udpSum == 0 ? 0xFFFF : udpSum) & 0xFF)
        return header + udp
    }
    
    static func sealedIPv6(payload: [UInt8]) -> [UInt8] {
        let server = DNSTunnelAddresses.standard
        let udpLength = 8 + payload.count
        var udp: [UInt8] = [0xC0, 0x01, 0, 53, UInt8(udpLength >> 8), UInt8(udpLength & 0xFF), 0, 0] + payload
        let pseudo = server.ipv6Interface + server.ipv6Server + [0, 0, UInt8(udpLength >> 8), UInt8(udpLength & 0xFF), 0, 0, 0, 17]
        let udpSum = sum(pseudo + udp)
        udp[6] = UInt8((udpSum == 0 ? 0xFFFF : udpSum) >> 8)
        udp[7] = UInt8((udpSum == 0 ? 0xFFFF : udpSum) & 0xFF)
        return [0x60, 0, 0, 0, UInt8(udpLength >> 8), UInt8(udpLength & 0xFF), 17, 64] + server.ipv6Interface + server.ipv6Server + udp
    }
    
    /// The RFC 1071 checksum, with the end-around carry folded after each word.
    private static func sum(_ data: [UInt8]) -> UInt16 {
        var bytes = data
        if bytes.count % 2 == 1 {
            bytes.append(0)
        }
        var accumulator: UInt16 = 0
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let (total, overflow) = accumulator.addingReportingOverflow(UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
            accumulator = total &+ (overflow ? 1 : 0)
        }
        return ~accumulator
    }
}
