//
//  DNSExchangeCheckTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder

private let queryFlags: UInt16 = 0x0100
private let responseFlags: UInt16 = 0x8180

private func query(
    id: UInt16 = 0x1234,
    flags: UInt16 = queryFlags,
    labels: [String] = ["example", "com"],
    type: DNSRecordType = .a,
    recordClass: DNSRecordClass = .internet
) -> [UInt8] {
    Wire.header(id: id, flags: flags, qd: 1) + Wire.question(Wire.name(labels), type: type, recordClass: recordClass)
}

private func response(
    id: UInt16 = 0x1234,
    flags: UInt16 = responseFlags,
    labels: [String] = ["example", "com"],
    type: DNSRecordType = .a,
    recordClass: DNSRecordClass = .internet
) -> [UInt8] {
    query(id: id, flags: flags, labels: labels, type: type, recordClass: recordClass)
}

private func identity(of wire: [UInt8]) throws -> DNSQueryIdentity {
    try DNSExchangeCheck.query(wire).identity
}

private let malformedCases: [MalformedCase] = [
    MalformedCase(name: "empty", bytes: [], expected: .empty),
    MalformedCase(name: "shorter than the header", bytes: [0x12, 0x34, 0x81], expected: .truncated),
    MalformedCase(name: "a question cut mid-name", bytes: Array(query().dropLast(8)), expected: .truncated),
    MalformedCase(name: "a name pointer to its own position", bytes: Wire.header(qd: 1) + Wire.pointer(12) + Wire.be16(1) + Wire.be16(1), expected: .forwardPointer),
    MalformedCase(name: "a name pointer into the header", bytes: Wire.header(qd: 1) + Wire.pointer(4) + Wire.be16(1) + Wire.be16(1), expected: .invalidPointer),
    MalformedCase(name: "bytes after the last record", bytes: query() + [0x00], expected: .trailingBytes),
    MalformedCase(name: "65,536 bytes", bytes: [UInt8](repeating: 0, count: DNSLimits.maximumMessageLength + 1), expected: .oversizeMessage)
]

/// TB10: a query comes from any local process and a response from the path to a
/// resolver. A response is dropped unless it answers the query the proxy sent.
@Suite("DNS exchange check")
struct DNSExchangeCheckTests {
    // MARK: Queries
    
    @Test
    func `A query yields its ID and its one question`() throws {
        let identity = try identity(of: query(id: 0xBEEF, labels: ["example", "org"], type: .aaaa))
        
        #expect(identity.id == 0xBEEF)
        #expect(identity.question == DNSQuestion(name: Wire.dnsName("example", "org"), type: .aaaa, recordClass: .internet))
    }
    
    @Test
    func `A message with the response flag is not a query`() {
        #expect(throws: DNSExchangeRejection.notAQuery) {
            try DNSExchangeCheck.query(query(flags: responseFlags))
        }
    }
    
    @Test
    func `A query with no question asks nothing`() {
        #expect(throws: DNSExchangeRejection.noQuestion) {
            try DNSExchangeCheck.query(Wire.header(flags: queryFlags, qd: 0))
        }
    }
    
    @Test
    func `A query with two questions is refused, not cut to the first`() {
        let wire = Wire.header(qd: 2) + Wire.question(Wire.name(["a", "test"]), type: .a) + Wire.question(Wire.name(["b", "test"]), type: .a)
        
        #expect(throws: DNSExchangeRejection.malformed(.tooManyQuestions)) {
            try DNSExchangeCheck.query(wire)
        }
    }
    
    @Test
    func `A query that carries answer records still parses as a query`() throws {
        let wire = Wire.header(qd: 1, an: 1)
            + Wire.question(Wire.name(["example", "com"]), type: .a)
            + Wire.record(Wire.pointer(12), type: .a, rdata: Wire.Sample.ipv4Address)
        
        #expect(try identity(of: wire).id == 0x1234)
    }
    
    // MARK: Responses
    
    @Test
    func `A response that repeats the ID and the question is accepted`() throws {
        let asked = try identity(of: query())
        
        try DNSExchangeCheck.response(response(), to: asked)
    }
    
    @Test
    func `A response with the response flag clear is not an answer`() throws {
        let asked = try identity(of: query())
        
        #expect(throws: DNSExchangeRejection.notAResponse) {
            try DNSExchangeCheck.response(response(flags: queryFlags), to: asked)
        }
    }
    
    @Test(arguments: [UInt16(0x1235), 0x0000, 0xFFFF, 0x3412])
    func `A response with another ID is a spoof and is refused`(spoofedID: UInt16) throws {
        let asked = try identity(of: query(id: 0x1234))
        
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try DNSExchangeCheck.response(response(id: spoofedID), to: asked)
        }
    }
    
    @Test
    func `A guessed ID with another name is refused`() throws {
        let asked = try identity(of: query())
        
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(response(labels: ["evil", "example", "com"]), to: asked)
        }
    }
    
    @Test
    func `A guessed ID with another type is refused`() throws {
        let asked = try identity(of: query(type: .a))
        
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(response(type: .aaaa), to: asked)
        }
    }
    
    @Test
    func `A guessed ID with another class is refused`() throws {
        let asked = try identity(of: query(recordClass: .internet))
        
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(response(recordClass: .any), to: asked)
        }
    }
    
    @Test(arguments: [["Example", "com"], ["example", "COM"], ["EXAMPLE", "COM"], ["eXaMpLe", "cOm"]])
    func `A name that differs only by case is a mismatch: the match is byte for byte`(labels: [String]) throws {
        let asked = try identity(of: query(labels: ["example", "com"]))
        
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(response(labels: labels), to: asked)
        }
    }
    
    @Test
    func `A 0x20 randomized query accepts only its own echo`() throws {
        let randomized = ["eXaMpLe", "cOm"]
        let asked = try identity(of: query(labels: randomized))
        
        try DNSExchangeCheck.response(response(labels: randomized), to: asked)
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(response(labels: ["example", "com"]), to: asked)
        }
    }
    
    @Test
    func `A response with no question cannot be tied to its query`() throws {
        let asked = try identity(of: query())
        
        #expect(throws: DNSExchangeRejection.noQuestion) {
            try DNSExchangeCheck.response(Wire.header(id: 0x1234, flags: responseFlags, qd: 0), to: asked)
        }
    }
    
    @Test
    func `A response with no question and another ID fails on the ID first`() throws {
        let asked = try identity(of: query())
        
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try DNSExchangeCheck.response(Wire.header(id: 0x4321, flags: responseFlags, qd: 0), to: asked)
        }
    }
    
    @Test
    func `A truncated response with the right ID and question is still the answer`() throws {
        let asked = try identity(of: query())
        
        try DNSExchangeCheck.response(response(flags: 0x8380), to: asked)
    }
    
    // MARK: The parse the check was made on (ADR 0035 D1)
    
    private func answered(id: UInt16 = 0x1234, labels: [String] = ["example", "com"]) -> [UInt8] {
        Wire.header(id: id, flags: responseFlags, qd: 1, an: 1)
            + Wire.question(Wire.name(labels), type: .a)
            + Wire.record(Wire.pointer(12), type: .a, ttl: 300, rdata: Wire.Sample.ipv4Address)
    }
    
    @Test
    func `An accepted response returns the message it parsed, answers included`() throws {
        let asked = try identity(of: query())
        let wire = answered()
        
        let checked = try DNSExchangeCheck.response(wire, to: asked)
        let message = checked.message
        
        #expect(checked.wire == wire)
        #expect(try message == DNSMessage(wire: wire))
        #expect(message.header.id == asked.id)
        #expect(message.question == asked.question)
        #expect(message.answers.map(\.ttl) == [300])
        #expect(message.answers.first?.data == .a(Wire.Sample.ipv4Value))
    }
    
    @Test
    func `A refused response returns no message`() throws {
        let asked = try identity(of: query())
        
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try DNSExchangeCheck.response(answered(id: 0x4321), to: asked)
        }
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(answered(labels: ["evil", "example", "com"]), to: asked)
        }
    }
    
    @Test
    func `A response identity carries the message its ID and question were read from`() throws {
        let wire = answered(id: 0x0042, labels: ["eXaMpLe", "com"])
        
        let identity = try DNSExchangeCheck.responseIdentity(wire)
        
        #expect(try identity.message == DNSMessage(wire: wire))
        #expect(identity.id == identity.message.header.id)
        #expect(identity.question == identity.message.question)
        #expect(identity.message.answers.count == 1)
    }
    
    // MARK: Pipelined queries
    
    private func pipeline() throws -> [DNSQueryIdentity] {
        try [
            identity(of: query(id: 1, labels: ["one", "test"])),
            identity(of: query(id: 2, labels: ["two", "test"])),
            identity(of: query(id: 3, labels: ["three", "test"], type: .aaaa))
        ]
    }
    
    @Test(arguments: [0, 1, 2])
    func `A response is matched to the open query it answers`(position: Int) throws {
        let open = try pipeline()
        let answered = open[position]
        let reply = Wire.header(id: answered.id, flags: responseFlags, qd: 1)
            + Wire.question(Wire.name(answered.question.name.labels.map { String(decoding: $0, as: UTF8.self) }), type: answered.question.type)
        
        #expect(try DNSExchangeCheck.response(reply, among: open) == position)
    }
    
    @Test
    func `A response that matches no open query is refused`() throws {
        let open = try pipeline()
        
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try DNSExchangeCheck.response(response(id: 99, labels: ["one", "test"]), among: open)
        }
    }
    
    @Test
    func `A known ID with another question matches nothing`() throws {
        let open = try pipeline()
        
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(response(id: 2, labels: ["one", "test"]), among: open)
        }
    }
    
    @Test
    func `A reused ID picks the query whose question matches`() throws {
        let open = try [
            identity(of: query(id: 7, labels: ["first", "test"])),
            identity(of: query(id: 7, labels: ["second", "test"]))
        ]
        
        #expect(try DNSExchangeCheck.response(response(id: 7, labels: ["second", "test"]), among: open) == 1)
        #expect(try DNSExchangeCheck.response(response(id: 7, labels: ["first", "test"]), among: open) == 0)
    }
    
    @Test
    func `With no open query every response is refused`() {
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try DNSExchangeCheck.response(response(), among: [])
        }
    }
    
    @Test
    func `A response that is not a response is refused before any query is compared`() throws {
        #expect(throws: DNSExchangeRejection.notAResponse) {
            try DNSExchangeCheck.response(query(id: 1, labels: ["one", "test"]), among: pipeline())
        }
    }
    
    // MARK: Malformed bytes
    
    @Test(arguments: malformedCases)
    func `A query that does not parse maps to its parse error`(testCase: MalformedCase) {
        #expect(throws: DNSExchangeRejection.malformed(testCase.expected)) {
            try DNSExchangeCheck.query(testCase.bytes)
        }
    }
    
    @Test(arguments: malformedCases)
    func `A response that does not parse maps to its parse error, whatever the open queries`(testCase: MalformedCase) throws {
        let asked = try identity(of: query())
        
        #expect(throws: DNSExchangeRejection.malformed(testCase.expected)) {
            try DNSExchangeCheck.response(testCase.bytes, to: asked)
        }
        #expect(throws: DNSExchangeRejection.malformed(testCase.expected)) {
            try DNSExchangeCheck.response(testCase.bytes, among: [asked, asked])
        }
    }
    
    // MARK: Strict admission
    
    private static let nonStandardOpcodes: [UInt8] = Array(1...15)
    private static let otherClasses: [UInt16] = [0, 2, 3, 4, 254, 255, 0x8001, 0xFFFF]
    
    @Test
    func `An admitted query holds the parsed message and the identity of the same parse`() throws {
        let admitted = try DNSExchangeCheck.query(query(id: 0xBEEF, labels: ["Example", "ORG"], type: .aaaa))
        let question = DNSQuestion(name: Wire.dnsName("Example", "ORG"), type: .aaaa, recordClass: .internet)
        
        #expect(admitted.message.header.id == 0xBEEF)
        #expect(admitted.message.question == question)
        #expect(admitted.identity.id == 0xBEEF)
        #expect(admitted.identity.question == question)
    }
    
    @Test
    func `A query may carry OPT and RD or not`() throws {
        let withOPT = Wire.header(flags: queryFlags, qd: 1, ar: 1)
            + Wire.question(Wire.name(["example", "com"]), type: .a)
            + Wire.record([0], type: .opt, recordClass: DNSRecordClass(rawValue: 1232), ttl: 0x8000)
        
        #expect(try DNSExchangeCheck.query(withOPT).message.opt != nil)
        #expect(try DNSExchangeCheck.query(query(flags: 0x0000)).message.header.recursionDesired == false)
    }
    
    @Test(arguments: nonStandardOpcodes)
    func `A query with an opcode other than 0 is unsupported`(opcode: UInt8) {
        let flags = UInt16(opcode) << 11 | queryFlags
        
        #expect(throws: DNSExchangeRejection.unsupportedOpcode) {
            try DNSExchangeCheck.query(query(flags: flags))
        }
    }
    
    @Test(arguments: [UInt8(1), 2, 4, 5])
    func `NOTIFY, UPDATE, IQUERY and STATUS are named by number and refused, not forwarded`(opcode: UInt8) {
        let wire = query(flags: UInt16(opcode) << 11)
        
        #expect(throws: DNSExchangeRejection.unsupportedOpcode) {
            try DNSExchangeCheck.query(wire)
        }
    }
    
    @Test(arguments: [DNSRecordClass(rawValue: 3), DNSRecordClass(rawValue: 4), .any])
    func `A query of class CH, HS or ANY is unsupported`(recordClass: DNSRecordClass) {
        let wire = query(recordClass: recordClass)
        
        #expect(throws: DNSExchangeRejection.unsupportedClass) {
            try DNSExchangeCheck.query(wire)
        }
    }
    
    @Test(arguments: otherClasses)
    func `A query of any class other than IN is unsupported`(rawValue: UInt16) {
        #expect(throws: DNSExchangeRejection.unsupportedClass) {
            try DNSExchangeCheck.query(query(recordClass: DNSRecordClass(rawValue: rawValue)))
        }
    }
    
    @Test
    func `The opcode is refused before the class`() {
        #expect(throws: DNSExchangeRejection.unsupportedOpcode) {
            try DNSExchangeCheck.query(query(flags: 0x2100, recordClass: DNSRecordClass(rawValue: 3)))
        }
    }
    
    @Test(arguments: [UInt16(0x8100), 0x8180, 0x8183, 0xA100])
    func `A query with the response flag set is not a query, whatever its opcode`(flags: UInt16) {
        #expect(throws: DNSExchangeRejection.notAQuery) {
            try DNSExchangeCheck.query(query(flags: flags))
        }
    }
    
    @Test
    func `A non-standard query with no question is refused for the missing question`() {
        #expect(throws: DNSExchangeRejection.noQuestion) {
            try DNSExchangeCheck.query(Wire.header(flags: 0x2100, qd: 0))
        }
    }
    
    @Test
    func `A query of 65,536 bytes is refused before the rules read it`() {
        #expect(throws: DNSExchangeRejection.malformed(.oversizeMessage)) {
            try DNSExchangeCheck.query([UInt8](repeating: 0, count: DNSLimits.maximumMessageLength + 1))
        }
    }
    
    // MARK: Query identity
    
    @Test(arguments: [("example", "com", DNSRecordType.a), ("Mixed", "CASE", .aaaa), ("_dmarc", "example", .txt)])
    func `The identity is the ID and the question of the admitted message`(first: String, second: String, type: DNSRecordType) throws {
        let admitted = try DNSExchangeCheck.query(query(id: 0xCAFE, labels: [first, second], type: type))
        
        #expect(admitted.identity.id == admitted.message.header.id)
        #expect(admitted.identity.question == admitted.message.question)
    }
    
    @Test
    func `The identity keeps the case of the question`() throws {
        let identity = try DNSExchangeCheck.query(query(labels: ["eXaMpLe", "CoM"])).identity
        
        try DNSExchangeCheck.response(response(labels: ["eXaMpLe", "CoM"]), to: identity)
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(response(labels: ["example", "com"]), to: identity)
        }
    }
    
    // MARK: Logging
    
    @Test
    func `Every rejection has a fixed name that carries no message content`() {
        let rejections: [DNSExchangeRejection] = [
            .notAQuery, .notAResponse, .noQuestion, .idMismatch, .questionMismatch
        ] + DNSParseError.allCases.map { .malformed($0) }
        
        for rejection in rejections {
            #expect(rejection.logName.allSatisfy { $0.isLetter || $0 == "." })
        }
        #expect(DNSExchangeRejection.malformed(.truncated).logName == "malformed.truncated")
        #expect(DNSExchangeRejection.idMismatch.logName == "idMismatch")
    }
    
    @Test
    func `The policy rejections have a fixed name that carries no message content`() {
        #expect(DNSExchangeRejection.unsupportedOpcode.logName == "unsupportedOpcode")
        #expect(DNSExchangeRejection.unsupportedClass.logName == "unsupportedClass")
        for rejection in [DNSExchangeRejection.unsupportedOpcode, .unsupportedClass, .queryTooLarge, .destinationNotDNS] {
            #expect(rejection.logName.allSatisfy { $0.isLetter })
        }
    }
    
    @Test
    func `A rejection of an inadmissible query never repeats the name it refused`() {
        let canary = "zq7canary"
        let refused = [
            query(flags: 0x2100, labels: [canary, "example"]),
            query(labels: [canary, "example"], recordClass: DNSRecordClass(rawValue: 3)),
            query(flags: responseFlags, labels: [canary, "example"])
        ]
        
        for wire in refused {
            do {
                _ = try DNSExchangeCheck.query(wire)
                Issue.record("a refused query was accepted")
            } catch {
                #expect(!error.logName.contains(canary))
                #expect(!String(describing: error).contains(canary))
            }
        }
    }
    
    @Test
    func `A rejection of a message with a recognizable name never repeats that name`() {
        let canary = "zq7canary"
        let wire = Wire.header(qd: 1) + Wire.question(Wire.name([canary, "example"]), type: .a) + [0x00]
        
        do {
            _ = try DNSExchangeCheck.query(wire)
            Issue.record("a message with trailing bytes was accepted")
        } catch {
            #expect(!error.logName.contains(canary))
            #expect(!String(describing: error).contains(canary))
        }
    }
}

struct MalformedCase: Sendable, CustomTestStringConvertible {
    let name: String
    let bytes: [UInt8]
    let expected: DNSParseError
    
    var testDescription: String {
        name
    }
}
