//
//  DNSMessageParsingTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder

private func expectedHeader(
    id: UInt16 = 0x1234,
    isResponse: Bool = false,
    opcode: UInt8 = 0,
    isAuthoritative: Bool = false,
    isTruncated: Bool = false,
    recursionDesired: Bool = false,
    recursionAvailable: Bool = false,
    isAuthenticData: Bool = false,
    checkingDisabled: Bool = false,
    responseCode: UInt8 = 0
) -> DNSHeader {
    DNSHeader(
        id: id,
        isResponse: isResponse,
        opcode: opcode,
        isAuthoritative: isAuthoritative,
        isTruncated: isTruncated,
        recursionDesired: recursionDesired,
        recursionAvailable: recursionAvailable,
        isAuthenticData: isAuthenticData,
        checkingDisabled: checkingDisabled,
        responseCode: responseCode
    )
}

struct FlagCase: Sendable, CustomTestStringConvertible {
    let flags: UInt16
    let expected: DNSHeader
    var testDescription: String {
        "flags 0x\(String(flags, radix: 16, uppercase: true))"
    }
}

/// ADR 0031 D3 and D5: strict parsing, and a parser that decides nothing: it exposes the bits.
@Suite("DNS message parsing")
struct DNSMessageParsingTests {
    // MARK: Header
    
    @Test
    func `An A query exposes the header bits and the question`() throws {
        let message = try DNSMessage(wire: Wire.Sample.aQuery)
        
        #expect(message.header == expectedHeader(recursionDesired: true))
        #expect(message.question == DNSQuestion(name: Wire.dnsName("example", "com"), type: .a, recordClass: .internet))
        #expect(message.answers.isEmpty)
        #expect(message.authorities.isEmpty)
        #expect(message.additionals.isEmpty)
        #expect(message.opt == nil)
    }
    
    @Test(arguments: [
        FlagCase(flags: 0x0000, expected: expectedHeader()),
        FlagCase(flags: 0x8000, expected: expectedHeader(isResponse: true)),
        FlagCase(flags: 0x0400, expected: expectedHeader(isAuthoritative: true)),
        FlagCase(flags: 0x0200, expected: expectedHeader(isTruncated: true)),
        FlagCase(flags: 0x0100, expected: expectedHeader(recursionDesired: true)),
        FlagCase(flags: 0x0080, expected: expectedHeader(recursionAvailable: true)),
        FlagCase(flags: 0x0020, expected: expectedHeader(isAuthenticData: true)),
        FlagCase(flags: 0x0010, expected: expectedHeader(checkingDisabled: true)),
        FlagCase(flags: 0x2800, expected: expectedHeader(opcode: 5)),
        FlagCase(flags: 0x000F, expected: expectedHeader(responseCode: 15)),
        // The reserved Z bit is ignored.
        FlagCase(flags: 0x0040, expected: expectedHeader()),
        FlagCase(
            flags: 0xFFFF,
            expected: expectedHeader(
                isResponse: true,
                opcode: 15,
                isAuthoritative: true,
                isTruncated: true,
                recursionDesired: true,
                recursionAvailable: true,
                isAuthenticData: true,
                checkingDisabled: true,
                responseCode: 15
            )
        )
    ])
    func `Each flag bit decodes to its own header field`(flagCase: FlagCase) throws {
        let wire = Wire.header(flags: flagCase.flags, qd: 1) + Wire.question(Wire.name(["example"]), type: .a)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.header == flagCase.expected)
    }
    
    // MARK: Compression and chains
    
    @Test
    func `An AAAA response follows a CNAME chain written with compression pointers`() throws {
        let message = try DNSMessage(wire: Wire.Sample.cnameChainResponse)
        
        #expect(message.header == expectedHeader(isResponse: true, recursionDesired: true, recursionAvailable: true))
        #expect(message.question == DNSQuestion(name: Wire.dnsName("www", "example", "com"), type: .aaaa, recordClass: .internet))
        #expect(message.answers == [
            DNSResourceRecord(
                name: Wire.dnsName("www", "example", "com"),
                type: .cname,
                recordClass: .internet,
                ttl: 300,
                data: .cname(Wire.dnsName("edge", "example", "com"))
            ),
            DNSResourceRecord(
                name: Wire.dnsName("edge", "example", "com"),
                type: .cname,
                recordClass: .internet,
                ttl: 120,
                data: .cname(Wire.dnsName("cdn", "example", "com"))
            ),
            DNSResourceRecord(
                name: Wire.dnsName("cdn", "example", "com"),
                type: .aaaa,
                recordClass: .internet,
                ttl: 60,
                data: .aaaa(Wire.Sample.ipv6Value)
            )
        ])
    }
    
    @Test
    func `NS records name their servers through pointers`() throws {
        let message = try DNSMessage(wire: Wire.Sample.nsResponse)
        
        #expect(message.header == expectedHeader(isResponse: true, isAuthoritative: true))
        #expect(message.answers.map(\.type) == [.ns, .ns])
        #expect(message.answers.map(\.data) == [
            .ns(Wire.dnsName("ns1", "example", "com")),
            .ns(Wire.dnsName("ns2", "example", "com"))
        ])
        #expect(message.answers.map(\.ttl) == [86_400, 86_400])
    }
    
    @Test
    func `A PTR answer reads an uncompressed name and a pointer owner`() throws {
        let message = try DNSMessage(wire: Wire.Sample.ptrResponse)
        
        let reverse = Wire.dnsName("4", "3", "2", "1", "in-addr", "arpa")
        #expect(message.question == DNSQuestion(name: reverse, type: .ptr, recordClass: .internet))
        #expect(message.answers == [
            DNSResourceRecord(
                name: reverse,
                type: .ptr,
                recordClass: .internet,
                ttl: 3600,
                data: .ptr(Wire.dnsName("host", "example", "com"))
            )
        ])
    }
    
    // MARK: Response shapes
    
    @Test
    func `NXDOMAIN carries rcode 3, no answers, and the SOA stays opaque`() throws {
        let message = try DNSMessage(wire: Wire.Sample.nxdomainResponse)
        
        #expect(message.header == expectedHeader(isResponse: true, recursionDesired: true, recursionAvailable: true, responseCode: 3))
        #expect(message.answers.isEmpty)
        #expect(message.authorities.count == 1)
        #expect(message.authorities[0].name == Wire.dnsName("example", "com"))
        #expect(message.authorities[0].type == .soa)
        // D3: a name inside an opaque type is not decompressed.
        #expect(message.authorities[0].data == .opaque(Wire.Sample.soaRData))
    }
    
    @Test
    func `A message with the TC flag set is parsed, not refused`() throws {
        let message = try DNSMessage(wire: Wire.Sample.truncatedResponse)
        
        #expect(message.header.isTruncated)
        #expect(message.header.isResponse)
        #expect(message.question != nil)
        #expect(message.answers.isEmpty)
    }
    
    @Test
    func `The EDNS OPT record is exposed, with the UDP size in the class field`() throws {
        let message = try DNSMessage(wire: Wire.Sample.ednsQuery)
        
        let opt = try #require(message.opt)
        #expect(opt.name.isRoot)
        #expect(opt.type == .opt)
        #expect(opt.recordClass.rawValue == Wire.Sample.udpPayloadSize)
        #expect(opt.ttl == 0x00008000)
        #expect(opt.data == .opaque(Wire.Sample.optOptions))
        #expect(message.additionals == [opt])
        #expect(message.header.isAuthenticData)
        #expect(message.header.recursionDesired)
    }
    
    @Test
    func `MX and TXT keep their raw RDATA, and the name in MX is not decompressed`() throws {
        let message = try DNSMessage(wire: Wire.Sample.txtMXResponse)
        
        #expect(message.answers.map(\.type) == [.mx, .txt])
        #expect(message.answers[0].data == .opaque(Wire.Sample.mxRData))
        #expect(message.answers[1].data == .opaque(Wire.Sample.txtRData))
        #expect(message.answers[0].name == Wire.dnsName("example", "com"))
    }
    
    @Test
    func `A TTL is kept as written, with no clamp`() throws {
        var wire = Wire.header(flags: 0x8180, qd: 1, an: 1) + Wire.question(Wire.name(["example"]), type: .a)
        wire += Wire.record(Wire.pointer(12), type: .a, ttl: 0xFFFFFFFF, rdata: Wire.Sample.ipv4Address)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.answers[0].ttl == 0xFFFFFFFF)
        #expect(message.answers[0].data == .a(Wire.Sample.ipv4Value))
    }
    
    // MARK: Boundaries that must be accepted
    
    @Test
    func `A root-name question has no labels`() throws {
        let message = try DNSMessage(wire: Wire.Sample.rootNSQuery)
        
        #expect(message.question?.name.isRoot == true)
        #expect(message.question?.name.labels.isEmpty == true)
        #expect(message.question?.type == .ns)
    }
    
    @Test
    func `A name of exactly 255 wire bytes is accepted`() throws {
        let labels = Wire.fillerLabels(wireLength: 255)
        let encoded = Wire.name(labels)
        #expect(encoded.count == 255)
        let wire = Wire.header(qd: 1) + Wire.question(encoded, type: .a)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.question?.name.labels == labels.map { Array($0.utf8) })
        #expect(message.question?.name.labels.map(\.count) == [63, 63, 63, 61])
    }
    
    @Test
    func `A name that reaches 255 bytes through a pointer is accepted`() throws {
        // 3 labels of 63 bytes make 193 on the wire; a 61-byte label and the pointer add 62.
        var wire = Wire.header(qd: 1, an: 1)
        let nameOffset = wire.count
        let tail = (0..<3).map { _ in String(repeating: "x", count: 63) }
        wire += Wire.question(Wire.name(tail), type: .a)
        let head = String(repeating: "y", count: 61)
        wire += Wire.record(Wire.name([head], endingWith: Wire.pointer(nameOffset)), type: .a, rdata: Wire.Sample.ipv4Address)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.answers[0].name.labels.count == 4)
        #expect(message.answers[0].name.labels.reduce(1) { $0 + 1 + $1.count } == 255)
    }
    
    @Test
    func `A name that follows exactly 127 compression pointers is accepted`() throws {
        let message = try DNSMessage(wire: Wire.pointerChainMessage(hops: DNSLimits.maximumPointerHops))
        
        #expect(message.answers.count == 2)
        #expect(message.answers[1].name == Wire.dnsName("a"))
        #expect(message.answers[1].data == .a(Wire.Sample.ipv4Value))
    }
    
    @Test
    func `A message with 1,024 records is accepted, counted across the three sections`() throws {
        let wire = Wire.minimalRecordsMessage(an: 400, ns: 400, ar: 224)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.answers.count == 400)
        #expect(message.authorities.count == 400)
        #expect(message.additionals.count == 224)
        #expect(message.answers.count + message.authorities.count + message.additionals.count == DNSLimits.maximumRecordCount)
    }
    
    @Test
    func `A message of exactly 65,535 bytes is accepted`() throws {
        let overhead = DNSLimits.headerLength + 1 + Wire.recordFixedLength
        let rdata = [UInt8](repeating: 0x41, count: DNSLimits.maximumMessageLength - overhead)
        let wire = Wire.header(an: 1) + Wire.record([0], type: .txt, rdata: rdata)
        #expect(wire.count == DNSLimits.maximumMessageLength)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.answers[0].data == .opaque(rdata))
    }
    
    // MARK: No question
    
    @Test
    func `A header-only message with QDCOUNT 0 has no question`() throws {
        let message = try DNSMessage(wire: Wire.header(flags: 0x8180))
        
        #expect(message.question == nil)
        #expect(message.answers.isEmpty)
        #expect(message.authorities.isEmpty)
        #expect(message.additionals.isEmpty)
        #expect(message.opt == nil)
    }
    
    @Test
    func `A FORMERR response with QDCOUNT 0 parses with rcode 1 and no question`() throws {
        // QR and RD set, rcode 1: what a server sends back for a query it cannot read.
        let message = try DNSMessage(wire: Wire.header(id: 0xBEEF, flags: 0x8101))
        
        #expect(message.question == nil)
        #expect(message.header == expectedHeader(id: 0xBEEF, isResponse: true, recursionDesired: true, responseCode: 1))
    }
    
    @Test
    func `A message with QDCOUNT 0 still parses its records`() throws {
        let wire = Wire.header(flags: 0x8180, an: 1) + Wire.record([0], type: .a, rdata: Wire.Sample.ipv4Address)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.question == nil)
        #expect(message.answers.count == 1)
    }
    
    // MARK: OPT owner
    
    @Test
    func `An OPT owner written as a pointer to a root name decodes to the root and is accepted`() throws {
        // The owner decodes to the root, so the strict "root owner" rule holds on the decoded
        // name, not on the one-byte encoding. RFC 6891 asks for the plain root octet; a
        // sender that compresses it is still read as the same name by any downstream reader.
        var wire = Wire.header(qd: 1, ar: 1) + Wire.question([0], type: .ns)
        wire += Wire.record(Wire.pointer(12), type: .opt, recordClass: DNSRecordClass(rawValue: 1232), ttl: 0)
        
        let message = try DNSMessage(wire: wire)
        
        let opt = try #require(message.opt)
        #expect(opt.name.isRoot)
        #expect(opt.recordClass.rawValue == 1232)
    }
    
    // MARK: Compression amplification (ADR 0031 D1, W1)
    
    /// A question name of 127 one-byte labels: 255 wire bytes, the longest a name can be.
    private static let longLabels: [String] = (0..<127).map { String(UnicodeScalar(UInt8(97 + $0 % 26))) }
    
    private static func amplificationMessage(answers: Int) -> [UInt8] {
        var wire = Wire.header(flags: 0x8180, qd: 1, an: UInt16(answers))
        wire += Wire.question(Wire.name(longLabels), type: .cname)
        // Owner and RDATA both point at the question name at offset 12.
        let record = Wire.record(Wire.pointer(12), type: .cname, rdata: Wire.pointer(12))
        for _ in 0..<answers {
            wire += record
        }
        return wire
    }
    
    @Test(arguments: [1023, 1024])
    func `Records that all point at one 127-label name parse, and the names stay bounded`(answers: Int) throws {
        let wire = Self.amplificationMessage(answers: answers)
        // The wire stays small: the amplification is in the decoded names only.
        #expect(wire.count < 17_000)
        let expected = DNSName(labels: Self.longLabels.map { Array($0.utf8) })
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.question?.name == expected)
        #expect(message.answers.count == answers)
        for record in message.answers {
            #expect(record.name == expected)
            #expect(record.data == .cname(expected))
        }
        #expect(expected.labelCount == 127)
        
        // The bound is structural: every decoded name is at most 255 wire bytes, and one
        // message decodes at most 1 + 2 * 1,024 names, so decoded name bytes cannot pass 2,049 * 255.
        let names = (message.question.map { [$0.name] } ?? []) + message.answers.flatMap { record -> [DNSName] in
            guard case .cname(let target) = record.data else { return [record.name] }
            return [record.name, target]
        }
        let decodedBytes = names.reduce(0) { total, name in
            let wireLength = name.labels.reduce(1) { $0 + 1 + $1.count }
            #expect(wireLength <= DNSLimits.maximumNameLength)
            return total + wireLength
        }
        #expect(names.count == 1 + 2 * answers)
        #expect(decodedBytes <= (1 + 2 * DNSLimits.maximumRecordCount) * DNSLimits.maximumNameLength)
        #expect(decodedBytes == names.count * DNSLimits.maximumNameLength)
    }
    
    // MARK: TTL offsets (ADR 0035 D4)
    
    @Test
    func `The TTL offsets point at the TTL field of every record but the OPT, in message order`() throws {
        var wire = Wire.header(flags: 0x8180, qd: 1, an: 2, ns: 1, ar: 3)
        wire += Wire.question(Wire.name(["example", "com"]), type: .a)
        var expected: [(offset: Int, ttl: UInt32)] = []
        var optOffset = 0
        func append(owner: [UInt8], type: DNSRecordType, ttl: UInt32, rdata: [UInt8], recordClass: DNSRecordClass = .internet) {
            let offset = wire.count + owner.count + 4
            if type == .opt {
                optOffset = offset
            } else {
                expected.append((offset, ttl))
            }
            wire += Wire.record(owner, type: type, recordClass: recordClass, ttl: ttl, rdata: rdata)
        }
        // A pointer owner and a literal owner have different lengths, so a fixed stride would miss.
        append(owner: Wire.pointer(12), type: .cname, ttl: 300, rdata: Wire.name(["edge"], endingWith: Wire.pointer(12)))
        append(owner: Wire.name(["edge", "example", "com"]), type: .a, ttl: 120, rdata: Wire.Sample.ipv4Address)
        append(owner: Wire.pointer(12), type: .soa, ttl: 600, rdata: Wire.Sample.soaRData)
        append(owner: Wire.pointer(12), type: .a, ttl: 200, rdata: Wire.Sample.ipv4Address)
        append(owner: [0], type: .opt, ttl: 0x8000, rdata: Wire.Sample.optOptions, recordClass: DNSRecordClass(rawValue: 1232))
        append(owner: Wire.pointer(12), type: .a, ttl: 100, rdata: Wire.Sample.ipv4Address)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.ttlOffsets == expected.map(\.offset))
        #expect(!message.ttlOffsets.contains(optOffset))
        #expect(message.ttlOffsets.allSatisfy { $0 + 4 <= wire.count })
        for (offset, ttl) in expected {
            #expect(Array(wire[offset..<offset + 4]) == Wire.be32(ttl))
        }
    }
    
    @Test
    func `In every valid sample the offsets read back the TTL of the record they belong to`() throws {
        for wire in Wire.Sample.corpus {
            let message = try DNSMessage(wire: wire)
            let records = (message.answers + message.authorities + message.additionals).filter { $0.type != .opt }
            
            #expect(message.ttlOffsets.count == records.count)
            for (offset, record) in zip(message.ttlOffsets, records) {
                #expect(Array(wire[offset..<offset + 4]) == Wire.be32(record.ttl))
            }
        }
    }
    
    @Test
    func `A message with no record but an OPT has no TTL offsets`() throws {
        #expect(try DNSMessage(wire: Wire.Sample.aQuery).ttlOffsets.isEmpty)
        #expect(try DNSMessage(wire: Wire.Sample.truncatedResponse).ttlOffsets.isEmpty)
        #expect(try DNSMessage(wire: Wire.Sample.ednsQuery).ttlOffsets.isEmpty)
    }
    
    @Test
    func `Two encodings of one message are equal although their offsets differ, and another TTL is not equal`() throws {
        func response(owner: [UInt8], ttl: UInt32 = 60) -> [UInt8] {
            Wire.header(flags: 0x8180, qd: 1, an: 1)
                + Wire.question(Wire.name(["example", "com"]), type: .a)
                + Wire.record(owner, type: .a, ttl: ttl, rdata: Wire.Sample.ipv4Address)
        }
        let compressed = try DNSMessage(wire: response(owner: Wire.pointer(12)))
        let literal = try DNSMessage(wire: response(owner: Wire.name(["example", "com"])))
        let older = try DNSMessage(wire: response(owner: Wire.pointer(12), ttl: 59))
        
        #expect(compressed.ttlOffsets != literal.ttlOffsets)
        #expect(compressed == literal)
        #expect(compressed != older)
    }
    
    // MARK: Entry points
    
    @Test
    func `The fuzz entry points agree with the initializer on valid and invalid input`() {
        let invalid: [[UInt8]] = [
            [],
            [0x00],
            Wire.Sample.aQuery + [0x00],
            Wire.header(qd: 2),
            [UInt8](repeating: 0, count: DNSLimits.maximumMessageLength + 1)
        ]
        
        for wire in Wire.Sample.corpus + invalid {
            let fromArray = DNSFuzzEntry.parse(wire)
            let fromBuffer = wire.withUnsafeBytes { DNSFuzzEntry.parse($0) }
            let direct: Result<DNSMessage, DNSParseError> = Result { () throws(DNSParseError) in try DNSMessage(wire: wire) }
            
            #expect(fromArray == direct)
            #expect(fromBuffer == direct)
        }
    }
    
    @Test
    func `The buffer entry point refuses an oversize buffer before it copies it`() {
        let wire = [UInt8](repeating: 0, count: DNSLimits.maximumMessageLength + 1)
        
        let result = wire.withUnsafeBytes { DNSFuzzEntry.parse($0) }
        
        #expect(result == .failure(.oversizeMessage))
    }
}
