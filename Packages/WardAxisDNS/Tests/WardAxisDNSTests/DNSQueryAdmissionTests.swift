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
        let identity = try DNSQueryAdmission.query(query(), destinationPort: 53)
        
        #expect(identity.id == 0x1234)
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
    
    @Test
    func `A refusal has a fixed log name`() {
        #expect(DNSExchangeRejection.queryTooLarge.logName == "queryTooLarge")
        #expect(DNSExchangeRejection.destinationNotDNS.logName == "destinationNotDNS")
    }
}
