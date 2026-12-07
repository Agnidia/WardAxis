//
//  DNSBlockedResponseTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder

private let queryID: UInt16 = 0xBEEF

/// "Blocked.Example" with its case: the answer must echo it, because a client that randomizes case (0x20) checks it.
private let askedName = Wire.name(["Blocked", "Example"])

private func queryWire(
    flags: UInt16 = 0x0100,
    name: [UInt8] = askedName,
    type: DNSRecordType = .a,
    recordClass: DNSRecordClass = .internet,
    withOPT: Bool = false,
    optTTL: UInt32 = 0
) -> [UInt8] {
    var wire = Wire.header(id: queryID, flags: flags, qd: 1, ar: withOPT ? 1 : 0)
    wire += Wire.question(name, type: type, recordClass: recordClass)
    if withOPT {
        wire += Wire.record([0], type: .opt, recordClass: DNSRecordClass(rawValue: 4096), ttl: optTTL)
    }
    return wire
}

private func admitted(_ wire: [UInt8]) throws -> DNSAdmittedQuery {
    try DNSExchangeCheck.query(wire)
}

private func answer(to wire: [UInt8]) throws -> [UInt8] {
    try DNSBlockedResponse.nxdomain(answering: admitted(wire))
}

/// The OPT record of a blocked answer: root name, type 41, UDP size 1232, extended RCODE and version 0,
/// the flags word, RDLENGTH 6, then option 15 of length 2 with info code 15.
private func expectedOPT(flags: UInt16) -> [UInt8] {
    [0x00, 0x00, 0x29, 0x04, 0xD0, 0x00, 0x00, UInt8(flags >> 8), UInt8(flags & 0xFF), 0x00, 0x06, 0x00, 0x0F, 0x00, 0x02, 0x00, 0x0F]
}

/// TB10: the bytes go back to the process that asked. They are built from the parsed query,
/// so the answer holds no byte of the query that the encoder did not check.
@Suite("DNS blocked response")
struct DNSBlockedResponseTests {
    // MARK: - Layout
    
    @Test
    func `A plain A query gets exactly the header, the question and nothing else`() throws {
        let wire = try answer(to: queryWire())
        
        let expected = Wire.header(id: queryID, flags: 0x8183, qd: 1) + Wire.question(askedName, type: .a)
        #expect(wire == expected)
    }
    
    @Test
    func `The answer is NXDOMAIN that echoes the ID and the question`() throws {
        let query = try admitted(queryWire())
        let wire = DNSBlockedResponse.nxdomain(answering: query)
        let response = try DNSMessage(wire: wire)
        
        #expect(response.header.id == 0xBEEF)
        #expect(response.header.isResponse)
        #expect(response.header.recursionDesired)
        #expect(response.header.recursionAvailable)
        #expect(!response.header.isAuthoritative)
        #expect(response.header.responseCode == 3)
        #expect(response.question == query.message.question)
        #expect(response.answers.isEmpty && response.authorities.isEmpty && response.additionals.isEmpty)
        try DNSExchangeCheck.response(wire, to: query.identity)
    }
    
    @Test
    func `The header sets QR, RA and RCODE 3 and leaves AA, TC and AD clear, and CD as the query had it`() throws {
        let response = try DNSMessage(wire: answer(to: queryWire()))
        
        #expect(response.header.isResponse)
        #expect(response.header.opcode == 0)
        #expect(!response.header.isAuthoritative)
        #expect(!response.header.isTruncated)
        #expect(!response.header.isAuthenticData)
        #expect(!response.header.checkingDisabled)
        #expect(response.header.recursionAvailable)
        #expect(response.header.responseCode == 3)
    }
    
    @Test
    func `The counts are one question and nothing else without OPT`() throws {
        let wire = try answer(to: queryWire())
        
        #expect(Array(wire[4..<12]) == [0, 1, 0, 0, 0, 0, 0, 0])
    }
    
    @Test(arguments: [(UInt16(0x0100), UInt16(0x8183)), (0x0000, 0x8083)])
    func `RD is copied both ways`(queryFlags: UInt16, answerFlags: UInt16) throws {
        let wire = try answer(to: queryWire(flags: queryFlags))
        
        #expect(Array(wire[2..<4]) == Wire.be16(answerFlags))
    }
    
    @Test
    func `No other flag of the query is copied`() throws {
        // AA, TC, RD, RA, a reserved bit and AD all set in the query; only RD survives.
        let wire = try answer(to: queryWire(flags: 0x0100 | 0x0400 | 0x0200 | 0x0080 | 0x0040 | 0x0020))
        
        #expect(Array(wire[2..<4]) == Wire.be16(0x8183))
    }
    
    @Test(arguments: [(UInt16(0x0110), UInt16(0x8193)), (0x0010, 0x8093), (0x0100, 0x8183), (0x0000, 0x8083)])
    func `CD is copied from the query, as RFC 4035 section 3.2.2 requires`(queryFlags: UInt16, answerFlags: UInt16) throws {
        let wire = try answer(to: queryWire(flags: queryFlags))
        let response = try DNSMessage(wire: wire)
        
        #expect(Array(wire[2..<4]) == Wire.be16(answerFlags))
        #expect(response.header.checkingDisabled == (queryFlags & 0x0010 != 0))
        #expect(response.header.responseCode == 3)
    }
    
    @Test
    func `CD is copied together with the OPT record and the question stays intact`() throws {
        let wire = try answer(to: queryWire(flags: 0x0110, withOPT: true, optTTL: 0x8000))
        
        let expected = Wire.header(id: queryID, flags: 0x8193, qd: 1, ar: 1) + Wire.question(askedName, type: .a) + expectedOPT(flags: 0x8000)
        #expect(wire == expected)
    }
    
    @Test
    func `Records a query carries are not repeated in the answer`() throws {
        let wire = Wire.header(id: queryID, qd: 1, an: 1, ns: 1)
            + Wire.question(askedName, type: .a)
            + Wire.record(Wire.pointer(12), type: .a, rdata: Wire.Sample.ipv4Address)
            + Wire.record(Wire.pointer(12), type: .ns, rdata: Wire.name(["ns"]))
        
        let blocked = try answer(to: wire)
        
        #expect(blocked == Wire.header(id: queryID, flags: 0x8183, qd: 1) + Wire.question(askedName, type: .a))
    }
    
    // MARK: - Question echo
    
    @Test(arguments: [["Blocked", "Example"], ["blocked", "example"], ["BLOCKED", "EXAMPLE"], ["bLoCkEd", "eXaMpLe"], ["_dmarc", "Ads", "Example"]])
    func `The question is echoed byte for byte with its original case`(labels: [String]) throws {
        let name = Wire.name(labels)
        let wire = try answer(to: queryWire(name: name))
        
        #expect(Array(wire[12...]) == Wire.question(name, type: .a))
    }
    
    @Test(arguments: [DNSRecordType.a, .aaaa, .https, .txt, .srv, .any, DNSRecordType(rawValue: 0xFFFE)])
    func `The type is echoed whatever it is`(type: DNSRecordType) throws {
        let wire = try answer(to: queryWire(type: type))
        
        #expect(Array(wire[12...]) == Wire.question(askedName, type: type))
    }
    
    @Test
    func `A name with a byte outside the host alphabet is still echoed as it came`() throws {
        // The name is not a host, but a blocked answer has to repeat the question or the client drops it.
        let name = Wire.name(["a.b", "exa mple"])
        
        #expect(try Array(answer(to: queryWire(name: name))[12...]) == Wire.question(name, type: .a))
    }
    
    @Test
    func `The longest legal name of 255 bytes encodes and round-trips`() throws {
        let name = Wire.name(Wire.fillerLabels(wireLength: DNSLimits.maximumNameLength))
        let query = try admitted(queryWire(name: name))
        let wire = DNSBlockedResponse.nxdomain(answering: query)
        
        #expect(wire.count == DNSLimits.headerLength + DNSLimits.maximumNameLength + 4)
        #expect(try DNSMessage(wire: wire).question == query.message.question)
        try DNSExchangeCheck.response(wire, to: query.identity)
    }
    
    @Test
    func `The longest name with OPT stays within the fixed bound`() throws {
        let name = Wire.name(Wire.fillerLabels(wireLength: DNSLimits.maximumNameLength))
        let wire = try answer(to: queryWire(name: name, withOPT: true))
        
        #expect(wire.count == DNSLimits.headerLength + DNSLimits.maximumNameLength + 4 + 17)
    }
    
    // MARK: - OPT
    
    @Test
    func `A query with OPT and no DO bit gets the exact OPT record`() throws {
        let wire = try answer(to: queryWire(withOPT: true, optTTL: 0))
        
        let expected = Wire.header(id: queryID, flags: 0x8183, qd: 1, ar: 1) + Wire.question(askedName, type: .a) + expectedOPT(flags: 0)
        #expect(wire == expected)
    }
    
    @Test
    func `A query with OPT and the DO bit gets the DO bit back`() throws {
        let wire = try answer(to: queryWire(withOPT: true, optTTL: 0x8000))
        
        let expected = Wire.header(id: queryID, flags: 0x8183, qd: 1, ar: 1) + Wire.question(askedName, type: .a) + expectedOPT(flags: 0x8000)
        #expect(wire == expected)
    }
    
    @Test(arguments: [false, true])
    func `A query with OPT gets OPT with the DO bit and Extended DNS Error 15`(dnssecOK: Bool) throws {
        let query = try admitted(queryWire(withOPT: true, optTTL: dnssecOK ? 0x8000 : 0))
        let response = try DNSMessage(wire: DNSBlockedResponse.nxdomain(answering: query))
        let opt = try #require(response.opt)
        
        #expect(opt.recordClass.rawValue == 1232)
        #expect(opt.ttl == (dnssecOK ? 0x8000 : 0))
        #expect(opt.data == .opaque([0x00, 0x0F, 0x00, 0x02, 0x00, 0x0F]))
        #expect(opt.name.isRoot)
        #expect(opt.type == .opt)
        #expect(response.additionals.count == 1)
    }
    
    @Test(arguments: [UInt32(0x01000000), 0x00010000, 0x7FFF, 0xFF007FFF, 0x00017FFF])
    func `Only the DO bit of the query OPT is copied: version, extended RCODE and reserved flags are not`(ttl: UInt32) throws {
        let response = try DNSMessage(wire: answer(to: queryWire(withOPT: true, optTTL: ttl)))
        
        #expect(try #require(response.opt).ttl == 0)
    }
    
    @Test
    func `Only the DO bit is copied when it comes with other flag bits`() throws {
        let response = try DNSMessage(wire: answer(to: queryWire(withOPT: true, optTTL: 0x0001FFFF)))
        
        #expect(try #require(response.opt).ttl == 0x8000)
    }
    
    @Test
    func `A query with OPT options does not carry them into the answer`() throws {
        var wire = Wire.header(id: queryID, flags: 0x0100, qd: 1, ar: 1) + Wire.question(askedName, type: .a)
        wire += Wire.record([0], type: .opt, recordClass: DNSRecordClass(rawValue: 4096), ttl: 0x8000, rdata: Wire.Sample.optOptions)
        
        let response = try DNSMessage(wire: answer(to: wire))
        
        #expect(try #require(response.opt).data == .opaque([0x00, 0x0F, 0x00, 0x02, 0x00, 0x0F]))
    }
    
    @Test
    func `A query without OPT gets no OPT`() throws {
        let response = try DNSMessage(wire: answer(to: queryWire()))
        
        #expect(response.opt == nil)
        #expect(response.header.responseCode == 3)
    }
    
    // MARK: - Queries that are never admitted, so never answered
    
    @Test
    func `A response, a non-standard query or a query without a question is not admitted`() {
        #expect(throws: DNSExchangeRejection.notAQuery) { try DNSExchangeCheck.query(queryWire(flags: 0x8100)) }
        #expect(throws: DNSExchangeRejection.unsupportedOpcode) { try DNSExchangeCheck.query(queryWire(flags: 0x2100)) }
        #expect(throws: DNSExchangeRejection.noQuestion) { try DNSExchangeCheck.query(Wire.header()) }
    }
    
    @Test(arguments: [UInt16(0x8100), 0x8180, 0x8183])
    func `A message with QR set is not admitted`(flags: UInt16) {
        #expect(throws: DNSExchangeRejection.notAQuery) { try DNSExchangeCheck.query(queryWire(flags: flags)) }
    }
    
    @Test(arguments: [UInt8(1), 2, 3, 4, 5, 6, 15])
    func `A query with a non-zero opcode is not admitted`(opcode: UInt8) {
        let flags = UInt16(opcode) << 11 | 0x0100
        
        #expect(throws: DNSExchangeRejection.unsupportedOpcode) { try DNSExchangeCheck.query(queryWire(flags: flags)) }
    }
    
    @Test
    func `A query without a question is not admitted, with or without OPT`() {
        let noQuestion = Wire.header(id: queryID, flags: 0x0100)
        let noQuestionWithOPT = Wire.header(id: queryID, flags: 0x0100, ar: 1) + Wire.record([0], type: .opt, recordClass: DNSRecordClass(rawValue: 4096), ttl: 0x8000)
        
        #expect(throws: DNSExchangeRejection.noQuestion) { try DNSExchangeCheck.query(noQuestion) }
        #expect(throws: DNSExchangeRejection.noQuestion) { try DNSExchangeCheck.query(noQuestionWithOPT) }
    }
    
    // MARK: - Exchange rules
    
    @Test(arguments: [false, true])
    func `The answer passes the exchange check against the original query identity`(withOPT: Bool) throws {
        let wire = queryWire(withOPT: withOPT, optTTL: 0x8000)
        let identity = try DNSExchangeCheck.query(wire).identity
        
        try DNSExchangeCheck.response(answer(to: wire), to: identity)
        #expect(try DNSExchangeCheck.response(answer(to: wire), among: [identity]) == 0)
    }
    
    @Test
    func `The answer to a query is refused for another query that differs by case or ID`() throws {
        let asked = try DNSExchangeCheck.query(queryWire()).identity
        let lowercase = try DNSExchangeCheck.query(queryWire(name: Wire.name(["blocked", "example"]))).identity
        let otherID = try DNSExchangeCheck.query(Wire.header(id: 0x0001, qd: 1) + Wire.question(askedName, type: .a)).identity
        let wire = try answer(to: queryWire())
        
        #expect(throws: DNSExchangeRejection.questionMismatch) { try DNSExchangeCheck.response(wire, to: lowercase) }
        #expect(throws: DNSExchangeRejection.idMismatch) { try DNSExchangeCheck.response(wire, to: otherID) }
        try DNSExchangeCheck.response(wire, to: asked)
    }
    
    @Test(arguments: [false, true])
    func `The framed answer round-trips through the stream framer and passes the exchange check`(withOPT: Bool) throws {
        let query = queryWire(withOPT: withOPT, optTTL: 0x8000)
        let identity = try DNSExchangeCheck.query(query).identity
        let message = try answer(to: query)
        let framed = try #require(DNSStreamFramer.frame(message))
        
        #expect(framed.count == DNSStreamFramer.prefixLength + message.count)
        #expect(Array(framed.prefix(DNSStreamFramer.prefixLength)) == Wire.be16(UInt16(message.count)))
        var framer = DNSStreamFramer()
        let frames = try framer.push(framed)
        #expect(frames == [message])
        try DNSExchangeCheck.response(#require(frames.first), to: identity)
        #expect(framer.bufferedLength == 0)
    }
    
    @Test
    func `The framed answer survives arrival one byte at a time`() throws {
        let message = try answer(to: queryWire(withOPT: true, optTTL: 0x8000))
        let framed = try #require(DNSStreamFramer.frame(message))
        var framer = DNSStreamFramer()
        var frames: [[UInt8]] = []
        
        for byte in framed {
            try frames += framer.push([byte])
        }
        
        #expect(frames == [message])
    }
    
    @Test
    func `The answer is deterministic: the same query gives the same bytes`() throws {
        let wire = queryWire(withOPT: true, optTTL: 0x8000)
        
        #expect(try answer(to: wire) == answer(to: wire))
    }
}

private func failure(to wire: [UInt8]) throws -> [UInt8] {
    try DNSBlockedResponse.servfail(answering: admitted(wire))
}

/// The OPT record of a SERVFAIL: the same fixed part as the blocked answer, and RDLENGTH 0.
private func expectedBareOPT(flags: UInt16) -> [UInt8] {
    [0x00, 0x00, 0x29, 0x04, 0xD0, 0x00, 0x00, UInt8(flags >> 8), UInt8(flags & 0xFF), 0x00, 0x00]
}

/// TB10: SERVFAIL answers a query whose resolver answer was refused. It is built from the
/// parsed query like the blocked answer, and says nothing that would read as a policy block.
@Suite("DNS server failure response")
struct DNSServerFailureResponseTests {
    @Test
    func `A plain query gets exactly the header with RCODE 2, the question and nothing else`() throws {
        let wire = try failure(to: queryWire())
        
        #expect(wire == Wire.header(id: queryID, flags: 0x8182, qd: 1) + Wire.question(askedName, type: .a))
    }
    
    @Test(arguments: [(UInt16(0x0100), UInt16(0x8182)), (0x0000, 0x8082), (0x0110, 0x8192), (0x0010, 0x8092)])
    func `RD and CD are copied from the query, and QR and RA are set`(queryFlags: UInt16, answerFlags: UInt16) throws {
        let wire = try failure(to: queryWire(flags: queryFlags))
        
        #expect(Array(wire[2..<4]) == Wire.be16(answerFlags))
    }
    
    @Test
    func `No other flag of the query is copied`() throws {
        let wire = try failure(to: queryWire(flags: 0x0100 | 0x0400 | 0x0200 | 0x0080 | 0x0040 | 0x0020))
        
        #expect(Array(wire[2..<4]) == Wire.be16(0x8182))
    }
    
    @Test
    func `A query with OPT and no DO bit gets an OPT record with no option`() throws {
        let wire = try failure(to: queryWire(withOPT: true, optTTL: 0))
        
        let expected = Wire.header(id: queryID, flags: 0x8182, qd: 1, ar: 1) + Wire.question(askedName, type: .a) + expectedBareOPT(flags: 0)
        #expect(wire == expected)
    }
    
    @Test
    func `A query with OPT and the DO bit gets the DO bit back`() throws {
        let wire = try failure(to: queryWire(flags: 0x0110, withOPT: true, optTTL: 0x8000))
        
        let expected = Wire.header(id: queryID, flags: 0x8192, qd: 1, ar: 1) + Wire.question(askedName, type: .a) + expectedBareOPT(flags: 0x8000)
        #expect(wire == expected)
    }
    
    @Test(arguments: [false, true])
    func `No Extended DNS Error is carried, so it cannot read as a policy block`(dnssecOK: Bool) throws {
        let response = try DNSMessage(wire: failure(to: queryWire(withOPT: true, optTTL: dnssecOK ? 0x8000 : 0)))
        let opt = try #require(response.opt)
        
        #expect(opt.recordClass.rawValue == 1232)
        #expect(opt.ttl == (dnssecOK ? 0x8000 : 0))
        #expect(opt.data == .opaque([]))
        #expect(response.header.responseCode == 2)
    }
    
    @Test
    func `It differs from the blocked answer in the response code and the Extended DNS Error only`() throws {
        let query = try admitted(queryWire(withOPT: true, optTTL: 0x8000))
        let blocked = DNSBlockedResponse.nxdomain(answering: query)
        let failed = DNSBlockedResponse.servfail(answering: query)
        
        #expect(blocked.count == failed.count + 6)
        #expect(Array(blocked[0..<3]) == Array(failed[0..<3]))
        #expect(blocked[3] & 0xF0 == failed[3] & 0xF0)
        #expect(Array(blocked[4..<(failed.count - 2)]) == Array(failed[4..<(failed.count - 2)]))
    }
    
    @Test(arguments: [false, true])
    func `The answer passes the exchange check against the original query identity`(withOPT: Bool) throws {
        let wire = queryWire(withOPT: withOPT, optTTL: 0x8000)
        let identity = try DNSExchangeCheck.query(wire).identity
        
        let checked = try DNSExchangeCheck.response(failure(to: wire), to: identity)
        #expect(checked.message.header.responseCode == 2)
        #expect(try DNSExchangeCheck.response(failure(to: wire), among: [identity]) == 0)
    }
    
    @Test
    func `The question keeps the case the client sent`() throws {
        let wire = try failure(to: queryWire())
        
        #expect(Array(wire[12...]) == Wire.question(askedName, type: .a))
    }
    
    @Test(arguments: [DNSRecordType.a, .aaaa])
    func `It answers the type that was asked`(type: DNSRecordType) throws {
        let query = try admitted(queryWire(type: type))
        let response = try DNSMessage(wire: DNSBlockedResponse.servfail(answering: query))
        
        #expect(response.question == query.message.question)
        #expect(response.answers.isEmpty && response.authorities.isEmpty)
    }
    
    @Test
    func `The longest name with OPT stays within the fixed bound`() throws {
        let name = Wire.name(Wire.fillerLabels(wireLength: DNSLimits.maximumNameLength))
        let wire = try failure(to: queryWire(name: name, withOPT: true))
        
        #expect(wire.count == DNSLimits.headerLength + DNSLimits.maximumNameLength + 4 + 11)
    }
    
    @Test
    func `The framed answer round-trips through the stream framer`() throws {
        let query = queryWire(withOPT: true, optTTL: 0x8000)
        let message = try failure(to: query)
        let framed = try #require(DNSStreamFramer.frame(message))
        var framer = DNSStreamFramer()
        
        #expect(try framer.push(framed) == [message])
    }
}
