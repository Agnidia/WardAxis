//
//  DNSQueryAdmissionTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private func query() -> [UInt8] {
    DNSWireBuilder.header(id: 0x1234, flags: 0x0100, qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name(["example", "com"]), type: .a)
}

/// TB10: the proxy forwards only to a resolver port and only a query of a bounded size, so a
/// local process cannot use it to reach another service or to push large payloads.
@Suite("DNS query admission")
struct DNSQueryAdmissionTests {
    @Test
    func `A query to port 53 is admitted`() throws {
        let admitted = try DNSQueryAdmission.query(query(), destinationPort: 53)
        
        #expect(admitted.message.header.id == 0x1234)
        #expect(admitted.identity.id == 0x1234)
        #expect(admitted.identity.question == admitted.message.question)
    }
    
    @Test(arguments: [UInt16(0), 22, 80, 443, 853, 5353, 54, 65_535])
    func `A query to another port is dropped`(port: UInt16) {
        #expect(throws: DNSExchangeRejection.destinationNotDNS) {
            try DNSQueryAdmission.query(query(), destinationPort: port)
        }
    }
    
    @Test
    func `A query to an endpoint without a port is dropped`() {
        #expect(throws: DNSExchangeRejection.destinationNotDNS) {
            try DNSQueryAdmission.query(query(), destinationPort: nil)
        }
    }
    
    @Test
    func `A query over 4,096 bytes is dropped before it is parsed`() {
        let oversize = [UInt8](repeating: 0, count: DNSProxyLimits.maximumQueryLength + 1)
        
        #expect(throws: DNSExchangeRejection.queryTooLarge) {
            try DNSQueryAdmission.query(oversize, destinationPort: 53)
        }
    }
    
    @Test
    func `A query of exactly 4,096 bytes passes the size rule`() throws {
        try DNSQueryAdmission.size(DNSProxyLimits.maximumQueryLength)
    }
    
    @Test
    func `The destination rule runs before the size rule`() {
        let oversize = [UInt8](repeating: 0, count: DNSProxyLimits.maximumQueryLength + 1)
        
        #expect(throws: DNSExchangeRejection.destinationNotDNS) {
            try DNSQueryAdmission.query(oversize, destinationPort: 80)
        }
    }
    
    // MARK: Strict rules after the cheap ones
    
    @Test(arguments: [UInt8(1), 2, 4, 5])
    func `A query with another opcode is refused once the port rule has passed`(opcode: UInt8) {
        let wire = DNSWireBuilder.header(flags: UInt16(opcode) << 11, qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name(["example", "com"]), type: .a)
        
        #expect(throws: DNSExchangeRejection.unsupportedOpcode) {
            try DNSQueryAdmission.query(wire, destinationPort: 53)
        }
        #expect(throws: DNSExchangeRejection.destinationNotDNS) {
            try DNSQueryAdmission.query(wire, destinationPort: 5353)
        }
    }
    
    @Test(arguments: [DNSRecordClass(rawValue: 3), DNSRecordClass(rawValue: 4), .any])
    func `A query of another class is dropped`(recordClass: DNSRecordClass) {
        let wire = DNSWireBuilder.header(qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name(["example", "com"]), type: .a, recordClass: recordClass)
        
        #expect(throws: DNSExchangeRejection.unsupportedClass) {
            try DNSQueryAdmission.query(wire, destinationPort: 53)
        }
    }
    
    @Test
    func `A query that is a response, has no question or has two is dropped`() {
        let response = DNSWireBuilder.header(flags: 0x8180, qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name(["example", "com"]), type: .a)
        let twoQuestions = DNSWireBuilder.header(qd: 2)
            + DNSWireBuilder.question(DNSWireBuilder.name(["a", "test"]), type: .a)
            + DNSWireBuilder.question(DNSWireBuilder.name(["b", "test"]), type: .a)
        
        #expect(throws: DNSExchangeRejection.notAQuery) { try DNSQueryAdmission.query(response, destinationPort: 53) }
        #expect(throws: DNSExchangeRejection.noQuestion) { try DNSQueryAdmission.query(DNSWireBuilder.header(), destinationPort: 53) }
        #expect(throws: DNSExchangeRejection.malformed(.tooManyQuestions)) { try DNSQueryAdmission.query(twoQuestions, destinationPort: 53) }
    }
    
    @Test
    func `A query that does not parse is dropped`() {
        #expect(throws: DNSExchangeRejection.malformed(.empty)) { try DNSQueryAdmission.query([], destinationPort: 53) }
        #expect(throws: DNSExchangeRejection.malformed(.truncated)) { try DNSQueryAdmission.query(Array(query().dropLast(3)), destinationPort: 53) }
        #expect(throws: DNSExchangeRejection.malformed(.trailingBytes)) { try DNSQueryAdmission.query(query() + [0], destinationPort: 53) }
    }
    
    @Test
    func `The rejections log a fixed name and never the refused name`() {
        let canary = "zq7canary"
        let wire = DNSWireBuilder.header(flags: 0x2100, qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name([canary, "example"]), type: .a)
        
        do {
            _ = try DNSQueryAdmission.query(wire, destinationPort: 53)
            Issue.record("a query with opcode 4 was accepted")
        } catch {
            #expect(error.logName == "unsupportedOpcode")
            #expect(!String(describing: error).contains(canary))
        }
    }
    
    @Test
    func `A refusal has a fixed log name`() {
        #expect(DNSExchangeRejection.queryTooLarge.logName == "queryTooLarge")
        #expect(DNSExchangeRejection.destinationNotDNS.logName == "destinationNotDNS")
    }
}
