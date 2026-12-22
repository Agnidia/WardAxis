//
//  DNSTunnelDatagramTests.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder

private let server = DNSTunnelAddresses.standard
private let client4: [UInt8] = [198, 18, 0, 1]
private let client6 = DNSTunnelAddresses.standard.ipv6Interface

/// The checksum written from the RFC alone, not from the code under test: 16-bit words added
/// with an end-around carry at every step, then complemented.
private func internetChecksum(_ data: [UInt8]) -> UInt16 {
    var bytes = data
    if bytes.count % 2 == 1 {
        bytes.append(0)
    }
    var accumulator: UInt16 = 0
    for index in stride(from: 0, to: bytes.count, by: 2) {
        let word = UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
        let (sum, overflow) = accumulator.addingReportingOverflow(word)
        accumulator = sum &+ (overflow ? 1 : 0)
    }
    return ~accumulator
}

private func be16(_ value: Int) -> [UInt8] {
    [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
}

/// A tunnel packet whose every field a test can break. The checksums are right unless a test
/// overrides them.
private struct Packet {
    enum Family {
        case ipv4
        case ipv6
    }
    
    var family: Family
    var source: [UInt8]
    var destination: [UInt8]
    var sourcePort = 49_152
    var destinationPort = 53
    var payload: [UInt8] = Wire.header(qd: 1) + Wire.question(Wire.name(["example", "com"]), type: .a)
    var transport: UInt8 = 17
    /// IPv4 only: the flags and fragment offset word.
    var flagsAndOffset = 0x4000
    var ttl: UInt8 = 64
    /// IPv4 only: option bytes after the 20-byte header, a multiple of 4.
    var options: [UInt8] = []
    /// Overrides for the lengths the IP and UDP headers declare.
    var ipLengthDelta = 0
    var udpLengthDelta = 0
    /// Overrides for the two checksum fields; `nil` computes the right one.
    var ipChecksum: UInt16?
    var udpChecksum: UInt16?
    /// A byte to flip after both checksums are written, to break the packet without fixing them.
    var corruptHeaderByte: Int?
    var corruptPayloadByte: Int?
    var trailing: [UInt8] = []
    
    static func ipv4(_ configure: (inout Packet) -> Void = { _ in }) -> [UInt8] {
        var packet = Packet(family: .ipv4, source: client4, destination: server.ipv4Server)
        configure(&packet)
        return packet.bytes()
    }
    
    static func ipv6(_ configure: (inout Packet) -> Void = { _ in }) -> [UInt8] {
        var packet = Packet(family: .ipv6, source: client6, destination: server.ipv6Server)
        configure(&packet)
        return packet.bytes()
    }
    
    func bytes() -> [UInt8] {
        let udpLength = 8 + payload.count
        var udp = be16(sourcePort) + be16(destinationPort) + be16(udpLength + udpLengthDelta) + [0, 0] + payload
        
        let pseudo: [UInt8] = switch family {
        case .ipv4:
            source + destination + [0, transport] + be16(udpLength)
        case .ipv6:
            source + destination + [0, 0, UInt8(udpLength >> 8), UInt8(udpLength & 0xFF)] + [0, 0, 0, transport]
        }
        var checksum = internetChecksum(pseudo + udp)
        if checksum == 0 {
            checksum = 0xFFFF
        }
        let udpField = udpChecksum ?? checksum
        udp[6] = UInt8(udpField >> 8)
        udp[7] = UInt8(udpField & 0xFF)
        
        var packet: [UInt8]
        switch family {
        case .ipv4:
            let headerLength = 20 + options.count
            let total = headerLength + udp.count
            var header: [UInt8] = [UInt8(0x40 | headerLength / 4), 0] + be16(total + ipLengthDelta) + [0x12, 0x34]
            header += be16(flagsAndOffset) + [ttl, transport, 0, 0] + source + destination + options
            let sum = ipChecksum ?? internetChecksum(header)
            header[10] = UInt8(sum >> 8)
            header[11] = UInt8(sum & 0xFF)
            packet = header + udp
        case .ipv6:
            packet = [0x60, 0, 0, 0] + be16(udp.count + ipLengthDelta) + [transport, ttl] + source + destination + udp
        }
        if let corruptHeaderByte {
            packet[corruptHeaderByte] ^= 0x01
        }
        if let corruptPayloadByte {
            packet[packet.count - payload.count + corruptPayloadByte] ^= 0x01
        }
        return packet + trailing
    }
}

private func parse(_ packet: [UInt8]) -> Result<DNSTunnelQuery, DNSTunnelDatagramError> {
    Result { () throws(DNSTunnelDatagramError) in try DNSTunnelDatagram.parse(packet) }
}

private func expectDropped(_ packet: [UInt8], _ error: DNSTunnelDatagramError, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(parse(packet) == .failure(error), sourceLocation: sourceLocation)
}

/// TB10: every packet comes from any process on the device; each malformed one is dropped with a typed, content-free error.
@Suite("DNS tunnel datagram")
struct DNSTunnelDatagramTests {
    // MARK: - Accepted packets
    
    @Test
    func `An IPv4 query is read with its requester and message`() throws {
        let payload = Wire.header(qd: 1) + Wire.question(Wire.name(["blocked", "wardaxis", "test"]), type: .aaaa)
        let query = try DNSTunnelDatagram.parse(Packet.ipv4 { $0.payload = payload
            $0.sourcePort = 40_000
        })
        
        #expect(query.family == .ipv4)
        #expect(query.source == client4)
        #expect(query.destination == server.ipv4Server)
        #expect(query.sourcePort == 40_000)
        #expect(query.payload == payload)
    }
    
    @Test
    func `An IPv6 query is read with its requester and message`() throws {
        let payload = Wire.header(qd: 1) + Wire.question(Wire.name(["example", "com"]), type: .a)
        let query = try DNSTunnelDatagram.parse(Packet.ipv6 { $0.payload = payload
            $0.sourcePort = 1025
        })
        
        #expect(query.family == .ipv6)
        #expect(query.source == client6)
        #expect(query.destination == server.ipv6Server)
        #expect(query.sourcePort == 1025)
        #expect(query.payload == payload)
    }
    
    @Test
    func `The payload is a fresh array that starts at index 0 and parses as a DNS message`() throws {
        for packet in [Packet.ipv4(), Packet.ipv6()] {
            let query = try DNSTunnelDatagram.parse(packet)
            
            #expect(query.payload.startIndex == 0)
            #expect(query.payload.indices == 0..<query.payload.count)
            let message = try DNSMessage(wire: query.payload)
            #expect(message.question != nil)
        }
    }
    
    @Test
    func `An odd-length payload sums with the pad byte`() throws {
        let odd = [UInt8](repeating: 0xAB, count: 31)
        
        #expect(try DNSTunnelDatagram.parse(Packet.ipv4 { $0.payload = odd }).payload == odd)
        #expect(try DNSTunnelDatagram.parse(Packet.ipv6 { $0.payload = odd }).payload == odd)
    }
    
    @Test
    func `An IPv4 header with options is read after its declared length`() throws {
        let packet = Packet.ipv4 { $0.options = [1, 1, 1, 0] }
        
        #expect(packet[0] == 0x46)
        #expect(try DNSTunnelDatagram.parse(packet).payload == Packet(family: .ipv4, source: client4, destination: server.ipv4Server).payload)
    }
    
    @Test
    func `The don't-fragment bit is allowed`() throws {
        _ = try DNSTunnelDatagram.parse(Packet.ipv4 { $0.flagsAndOffset = 0x4000 })
        _ = try DNSTunnelDatagram.parse(Packet.ipv4 { $0.flagsAndOffset = 0 })
    }
    
    @Test
    func `A zero UDP checksum is allowed over IPv4`() throws {
        let packet = Packet.ipv4 { $0.udpChecksum = 0 }
        
        #expect(try DNSTunnelDatagram.parse(packet).source == client4)
    }
    
    @Test
    func `The largest packet at the MTU is accepted over both versions`() throws {
        let ipv4 = [UInt8](repeating: 0x55, count: DNSTunnelLimits.mtu - 20 - 8)
        let ipv6 = [UInt8](repeating: 0x55, count: DNSTunnelLimits.mtu - 40 - 8)
        
        let first = Packet.ipv4 { $0.payload = ipv4 }
        let second = Packet.ipv6 { $0.payload = ipv6 }
        #expect(first.count == DNSTunnelLimits.mtu)
        #expect(second.count == DNSTunnelLimits.mtu)
        #expect(try DNSTunnelDatagram.parse(first).payload == ipv4)
        #expect(try DNSTunnelDatagram.parse(second).payload == ipv6)
    }
    
    @Test
    func `A custom server address is the only destination accepted`() throws {
        let other = DNSTunnelAddresses(
            ipv4Interface: [10, 0, 0, 1], ipv4Server: [10, 0, 0, 2],
            ipv6Interface: server.ipv6Interface, ipv6Server: server.ipv6Server,
            ipv4InterfaceText: "10.0.0.1", ipv4ServerText: "10.0.0.2",
            ipv6InterfaceText: server.ipv6InterfaceText, ipv6ServerText: server.ipv6ServerText
        )
        let packet = Packet.ipv4 { $0.destination = [10, 0, 0, 2] }
        
        #expect(try DNSTunnelDatagram.parse(packet, server: other).destination == [10, 0, 0, 2])
        #expect(throws: DNSTunnelDatagramError.wrongDestination) { try DNSTunnelDatagram.parse(packet) }
    }
    
    // MARK: - Reply
    
    @Test
    func `An IPv4 reply matches a packet built independently, with both checksums`() throws {
        let query = try DNSTunnelDatagram.parse(Packet.ipv4 { $0.sourcePort = 40_001 })
        let answer = Wire.header(flags: 0x8180, qd: 1, an: 1) + [UInt8](repeating: 7, count: 33)
        
        let reply = try #require(DNSTunnelDatagram.reply(to: query, payload: answer))
        
        var expected = Packet(family: .ipv4, source: server.ipv4Server, destination: client4)
        expected.sourcePort = 53
        expected.destinationPort = 40_001
        expected.payload = answer
        expected.flagsAndOffset = 0x4000
        #expect(reply == expected.bytes().withIPv4Identification(0))
        // The two checksums, recomputed from the bytes alone.
        #expect(internetChecksum(Array(reply[0..<20])) == 0)
        #expect(internetChecksum(server.ipv4Server + client4 + [0, 17] + be16(reply.count - 20) + Array(reply[20...])) == 0)
    }
    
    @Test
    func `An IPv6 reply matches a packet built independently, with the UDP checksum`() throws {
        let query = try DNSTunnelDatagram.parse(Packet.ipv6 { $0.sourcePort = 1234 })
        let answer = Wire.header(flags: 0x8180, qd: 1, an: 1) + [UInt8](repeating: 9, count: 20)
        
        let reply = try #require(DNSTunnelDatagram.reply(to: query, payload: answer))
        
        var expected = Packet(family: .ipv6, source: server.ipv6Server, destination: client6)
        expected.sourcePort = 53
        expected.destinationPort = 1234
        expected.payload = answer
        #expect(reply == expected.bytes())
        let udp = Array(reply[40...])
        let pseudo = server.ipv6Server + client6 + [0, 0, UInt8(udp.count >> 8), UInt8(udp.count & 0xFF)] + [0, 0, 0, 17]
        #expect(internetChecksum(pseudo + udp) == 0)
    }
    
    @Test
    func `A reply swaps the endpoints, sets the hop limit and has no fragment flags`() throws {
        let query = try DNSTunnelDatagram.parse(Packet.ipv4 { $0.sourcePort = 5000 })
        let reply = try #require(DNSTunnelDatagram.reply(to: query, payload: [1, 2, 3]))
        
        #expect(Array(reply[12..<16]) == server.ipv4Server)
        #expect(Array(reply[16..<20]) == client4)
        #expect(reply[8] == 64)
        #expect(reply[9] == 17)
        #expect(Int(reply[6]) << 8 | Int(reply[7]) == 0x4000)
        #expect(Array(reply[20..<24]) == [0, 53, 0x13, 0x88])
    }
    
    @Test
    func `A reply parses back when the requester's address is the server`() throws {
        let requester = DNSTunnelAddresses(
            ipv4Interface: server.ipv4Server, ipv4Server: client4,
            ipv6Interface: server.ipv6Server, ipv6Server: client6,
            ipv4InterfaceText: server.ipv4ServerText, ipv4ServerText: server.ipv4InterfaceText,
            ipv6InterfaceText: server.ipv6ServerText, ipv6ServerText: server.ipv6InterfaceText
        )
        for packet in [Packet.ipv4 { $0.sourcePort = 53 }, Packet.ipv6 { $0.sourcePort = 53 }] {
            let query = try DNSTunnelDatagram.parse(packet)
            let reply = try #require(DNSTunnelDatagram.reply(to: query, payload: [0xDE, 0xAD, 0xBE]))
            let echoed = try DNSTunnelDatagram.parse(reply, server: requester)
            
            #expect(echoed.payload == [0xDE, 0xAD, 0xBE])
            #expect(echoed.source == query.destination)
            #expect(echoed.destination == query.source)
            #expect(echoed.sourcePort == 53)
        }
    }
    
    @Test
    func `A reply with an odd payload carries a correct checksum`() throws {
        let query = try DNSTunnelDatagram.parse(Packet.ipv4())
        let reply = try #require(DNSTunnelDatagram.reply(to: query, payload: [UInt8](repeating: 0xFF, count: 101)))
        
        #expect(internetChecksum(server.ipv4Server + client4 + [0, 17] + be16(reply.count - 20) + Array(reply[20...])) == 0)
    }
    
    @Test
    func `A computed UDP checksum of zero is sent as all ones`() throws {
        let query = try DNSTunnelDatagram.parse(Packet.ipv4())
        // Search two payload bytes for the one whose true checksum is zero.
        var found: [UInt8]?
        for value in 0...0xFFFF {
            let payload = be16(value)
            let sum = internetChecksum(server.ipv4Server + client4 + [0, 17] + be16(10) + [0, 53, UInt8(query.sourcePort >> 8), UInt8(query.sourcePort & 0xFF), 0, 10, 0, 0] + payload)
            if sum == 0 {
                found = payload
                break
            }
        }
        let payload = try #require(found)
        
        let reply = try #require(DNSTunnelDatagram.reply(to: query, payload: payload))
        
        #expect(Array(reply[26..<28]) == [0xFF, 0xFF])
    }
    
    @Test
    func `A reply at the MTU is built and one byte more is refused`() throws {
        let ipv4 = try DNSTunnelDatagram.parse(Packet.ipv4())
        let ipv6 = try DNSTunnelDatagram.parse(Packet.ipv6())
        
        #expect(DNSTunnelDatagram.reply(to: ipv4, payload: [UInt8](repeating: 1, count: 1472))?.count == DNSTunnelLimits.mtu)
        #expect(DNSTunnelDatagram.reply(to: ipv4, payload: [UInt8](repeating: 1, count: 1473)) == nil)
        #expect(DNSTunnelDatagram.reply(to: ipv6, payload: [UInt8](repeating: 1, count: 1452))?.count == DNSTunnelLimits.mtu)
        #expect(DNSTunnelDatagram.reply(to: ipv6, payload: [UInt8](repeating: 1, count: 1453)) == nil)
    }
    
    @Test
    func `A reply to a huge payload is refused without a packet`() throws {
        let query = try DNSTunnelDatagram.parse(Packet.ipv4())
        
        #expect(DNSTunnelDatagram.reply(to: query, payload: [UInt8](repeating: 0, count: 65_000)) == nil)
    }
    
    // MARK: - Size and framing
    
    @Test
    func `An empty buffer is truncated`() {
        expectDropped([], .truncated)
    }
    
    @Test(arguments: [1, 5, 19])
    func `An IPv4 buffer shorter than its header is truncated`(count: Int) {
        expectDropped(Array(Packet.ipv4().prefix(count)), .truncated)
    }
    
    @Test(arguments: [1, 8, 39])
    func `An IPv6 buffer shorter than its header is truncated`(count: Int) {
        expectDropped(Array(Packet.ipv6().prefix(count)), .truncated)
    }
    
    @Test
    func `A packet over the MTU is dropped before any header is read`() {
        expectDropped(Packet.ipv4 { $0.payload = [UInt8](repeating: 0, count: 1473) }, .tooLarge)
        expectDropped(Packet.ipv6 { $0.payload = [UInt8](repeating: 0, count: 1453) }, .tooLarge)
        expectDropped([UInt8](repeating: 0, count: DNSTunnelLimits.mtu + 1), .tooLarge)
        expectDropped([UInt8](repeating: 0x45, count: 65_535), .tooLarge)
    }
    
    @Test
    func `The MTU is stricter than the query bound, so no query reaches the payload limit`() {
        #expect(DNSTunnelLimits.mtu - 28 < DNSProxyLimits.maximumQueryLength)
    }
    
    @Test
    func `An unknown IP version is dropped`() {
        for first: UInt8 in [0x00, 0x10, 0x30, 0x50, 0x70, 0xF5] {
            expectDropped([first] + [UInt8](repeating: 0, count: 60), .unsupportedVersion)
        }
    }
    
    @Test(arguments: [0x40, 0x41, 0x42, 0x43, 0x44])
    func `An IPv4 header length below five words is dropped`(first: Int) {
        expectDropped(Packet.ipv4().withFirstByte(UInt8(first)), .badHeaderLength)
    }
    
    @Test
    func `An IPv4 header length past the buffer is dropped`() {
        expectDropped(Array(Packet.ipv4().withFirstByte(0x4F).prefix(40)), .badHeaderLength)
    }
    
    @Test
    func `An IPv4 total length that disagrees with the buffer is dropped`() {
        expectDropped(Packet.ipv4 { $0.ipLengthDelta = 1 }, .lengthMismatch)
        expectDropped(Packet.ipv4 { $0.ipLengthDelta = -1 }, .lengthMismatch)
        expectDropped(Packet.ipv4 { $0.ipLengthDelta = 4000 }, .lengthMismatch)
        expectDropped(Packet.ipv4 { $0.trailing = [0] }, .lengthMismatch)
    }
    
    @Test
    func `An IPv6 payload length that disagrees with the buffer is dropped`() {
        expectDropped(Packet.ipv6 { $0.ipLengthDelta = 1 }, .lengthMismatch)
        expectDropped(Packet.ipv6 { $0.ipLengthDelta = -1 }, .lengthMismatch)
        expectDropped(Packet.ipv6 { $0.trailing = [0, 0] }, .lengthMismatch)
    }
    
    @Test
    func `A UDP length that disagrees with the rest of the packet is dropped`() {
        for delta in [1, -1, 100, -8] {
            expectDropped(Packet.ipv4 { $0.udpLengthDelta = delta }, .lengthMismatch)
            expectDropped(Packet.ipv6 { $0.udpLengthDelta = delta }, .lengthMismatch)
        }
    }
    
    @Test
    func `A packet that holds less than a UDP header is truncated`() {
        let ipv4 = Packet.ipv4 { $0.payload = [] }
        let ipv6 = Packet.ipv6 { $0.payload = [] }
        
        expectDropped(ipv4.fixingIPv4Length(to: ipv4.count - 1, dropping: 1), .truncated)
        expectDropped(ipv6.fixingIPv6Length(to: ipv6.count - 41, dropping: 1), .truncated)
    }
    
    @Test
    func `A datagram with no message is dropped`() {
        expectDropped(Packet.ipv4 { $0.payload = [] }, .emptyPayload)
        expectDropped(Packet.ipv6 { $0.payload = [] }, .emptyPayload)
    }
    
    // MARK: - IP header
    
    @Test(arguments: [0x2000, 0x2001, 0x0001, 0x00B9, 0x1FFF, 0x4001, 0x6000])
    func `An IPv4 fragment is dropped`(flagsAndOffset: Int) {
        expectDropped(Packet.ipv4 { $0.flagsAndOffset = flagsAndOffset }, .fragmented)
    }
    
    @Test(arguments: [6, 1, 2, 47, 50, 58, 0, 255] as [UInt8])
    func `An IPv4 protocol other than UDP is dropped`(proto: UInt8) {
        expectDropped(Packet.ipv4 { $0.transport = proto }, .notUDP)
    }
    
    @Test(arguments: [6, 58, 0, 43, 44, 60, 51, 50, 135, 255] as [UInt8])
    func `An IPv6 next header other than UDP is dropped, extension headers included`(next: UInt8) {
        expectDropped(Packet.ipv6 { $0.transport = next }, .notUDP)
    }
    
    @Test
    func `A wrong IPv4 header checksum is dropped`() {
        expectDropped(Packet.ipv4 { $0.ipChecksum = 0 }, .headerChecksum)
        expectDropped(Packet.ipv4 { $0.ipChecksum = 0xFFFF }, .headerChecksum)
        expectDropped(Packet.ipv4 { $0.corruptHeaderByte = 8 }, .headerChecksum)
        expectDropped(Packet.ipv4 { $0.corruptHeaderByte = 12 }, .headerChecksum)
        expectDropped(Packet.ipv4 { $0.corruptHeaderByte = 10 }, .headerChecksum)
    }
    
    @Test
    func `A destination other than the tunnel's DNS server is dropped`() {
        let others: [[UInt8]] = [[198, 18, 0, 1], [198, 18, 0, 3], [8, 8, 8, 8], [255, 255, 255, 255], [127, 0, 0, 1], [0, 0, 0, 0]]
        for destination in others {
            expectDropped(Packet.ipv4 { $0.destination = destination }, .wrongDestination)
        }
        var neighbour = server.ipv6Server
        neighbour[15] = 3
        let others6: [[UInt8]] = [client6, neighbour, [UInt8](repeating: 0, count: 16), [0x20, 0x01] + [UInt8](repeating: 0, count: 14)]
        for destination in others6 {
            expectDropped(Packet.ipv6 { $0.destination = destination }, .wrongDestination)
        }
    }
    
    @Test
    func `An IPv4 packet to the IPv6 server and the reverse are dropped`() {
        expectDropped(Packet.ipv4 { $0.destination = Array(server.ipv6Server.prefix(4)) }, .wrongDestination)
        expectDropped(Packet.ipv6 { $0.destination = [UInt8](repeating: 0, count: 12) + server.ipv4Server }, .wrongDestination)
    }
    
    // MARK: - UDP
    
    @Test(arguments: [0, 1, 52, 54, 853, 5353, 65_535])
    func `A destination port other than 53 is dropped`(port: Int) {
        expectDropped(Packet.ipv4 { $0.destinationPort = port }, .wrongPort)
        expectDropped(Packet.ipv6 { $0.destinationPort = port }, .wrongPort)
    }
    
    @Test
    func `A wrong UDP checksum is dropped over both versions`() {
        let good4 = Packet.ipv4()
        let field4 = Int(good4[26]) << 8 | Int(good4[27])
        
        expectDropped(Packet.ipv4 { $0.udpChecksum = UInt16((field4 + 1) & 0xFFFF) }, .udpChecksum)
        expectDropped(Packet.ipv4 { $0.corruptPayloadByte = 3 }, .udpChecksum)
        expectDropped(Packet.ipv6 { $0.udpChecksum = 0x1234 }, .udpChecksum)
        expectDropped(Packet.ipv6 { $0.corruptPayloadByte = 0 }, .udpChecksum)
    }
    
    @Test
    func `The pseudo header is part of the UDP checksum`() {
        let forOtherSource = Packet.ipv4 { $0.source = [198, 18, 0, 9] }
        let staleField = UInt16(forOtherSource[26]) << 8 | UInt16(forOtherSource[27])
        
        expectDropped(Packet.ipv4 { $0.udpChecksum = staleField }, .udpChecksum)
    }
    
    @Test
    func `A zero UDP checksum over IPv6 is dropped`() {
        expectDropped(Packet.ipv6 { $0.udpChecksum = 0 }, .missingUDPChecksum)
    }
    
    // MARK: - Error names
    
    @Test
    func `Every error has a distinct fixed log name`() {
        let all: [DNSTunnelDatagramError] = [
            .tooLarge, .truncated, .unsupportedVersion, .badHeaderLength, .lengthMismatch, .fragmented,
            .notUDP, .headerChecksum, .wrongDestination, .wrongPort, .udpChecksum, .missingUDPChecksum, .emptyPayload
        ]
        
        #expect(Set(all.map(\.logName)).count == all.count)
        #expect(all.allSatisfy { $0.logName.allSatisfy(\.isLetter) })
    }
    
    // MARK: - Addresses
    
    @Test
    func `The tunnel recognizes its own addresses by text and by bytes`() {
        for text in [server.ipv4InterfaceText, server.ipv4ServerText, server.ipv6InterfaceText, server.ipv6ServerText] {
            #expect(server.isTunnelAddress(text: text))
        }
        for bytes in [server.ipv4Interface, server.ipv4Server, server.ipv6Interface, server.ipv6Server] {
            #expect(server.isTunnelAddress(bytes: bytes))
        }
        #expect(!server.isTunnelAddress(text: "198.18.0.3"))
        #expect(!server.isTunnelAddress(text: "8.8.8.8"))
        #expect(!server.isTunnelAddress(bytes: [198, 18, 0, 3]))
        #expect(!server.isTunnelAddress(bytes: []))
    }
}

// MARK: - Packet edits

private extension [UInt8] {
    func withFirstByte(_ value: UInt8) -> [UInt8] {
        var copy = self
        copy[0] = value
        return copy
    }
    
    /// A copy with the identification replaced and the header checksum redone.
    func withIPv4Identification(_ value: UInt16) -> [UInt8] {
        var copy = self
        copy[4] = UInt8(value >> 8)
        copy[5] = UInt8(value & 0xFF)
        copy[10] = 0
        copy[11] = 0
        let sum = internetChecksum(Array(copy[0..<20]))
        copy[10] = UInt8(sum >> 8)
        copy[11] = UInt8(sum & 0xFF)
        return copy
    }
    
    /// A copy shortened by `dropping` bytes whose IPv4 total length and header checksum agree.
    func fixingIPv4Length(to total: Int, dropping: Int) -> [UInt8] {
        var copy = Array(dropLast(dropping))
        copy[2] = UInt8(total >> 8)
        copy[3] = UInt8(total & 0xFF)
        copy[10] = 0
        copy[11] = 0
        let sum = internetChecksum(Array(copy[0..<20]))
        copy[10] = UInt8(sum >> 8)
        copy[11] = UInt8(sum & 0xFF)
        return copy
    }
    
    func fixingIPv6Length(to payload: Int, dropping: Int) -> [UInt8] {
        var copy = Array(dropLast(dropping))
        copy[4] = UInt8(payload >> 8)
        copy[5] = UInt8(payload & 0xFF)
        return copy
    }
}
