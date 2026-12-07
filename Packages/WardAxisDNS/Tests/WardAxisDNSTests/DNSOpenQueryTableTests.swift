//
//  DNSOpenQueryTableTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private func identity(id: UInt16, label: String = "example") throws -> DNSQueryIdentity {
    try DNSExchangeCheck.query(DNSWireBuilder.header(id: id, flags: 0x0100, qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name([label, "com"]), type: .a)).identity
}

private func response(id: UInt16, label: String = "example") throws -> DNSResponseIdentity {
    try DNSExchangeCheck.responseIdentity(DNSWireBuilder.header(id: id, flags: 0x8180, qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name([label, "com"]), type: .a))
}

/// TB10: the watch decision for a TCP flow is a pure function of the table and the time.
@Suite("DNS open query table")
struct DNSOpenQueryTableTests {
    private let start = ContinuousClock.now
    
    private func table(inFlightLimit: Int = 32) -> DNSOpenQueryTable<Void> {
        DNSOpenQueryTable<Void>(now: start, inFlightLimit: inFlightLimit)
    }
    
    // MARK: Cap and matching
    
    @Test
    func `The per-flow cap refuses the query over it`() throws {
        var table = table(inFlightLimit: 2)
        
        #expect(try table.open(identity(id: 1), context: (), now: start))
        #expect(try table.open(identity(id: 2), context: (), now: start))
        #expect(try !table.open(identity(id: 3), context: (), now: start))
        #expect(table.count == 2)
    }
    
    @Test
    func `An answer removes its query and a second answer for it is rejected`() throws {
        var table = table()
        _ = try table.open(identity(id: 7), context: (), now: start)
        
        try table.answer(response(id: 7))
        #expect(table.count == 0)
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try table.answer(response(id: 7))
        }
    }
    
    @Test
    func `A response with a known ID and another question is rejected and leaves the query open`() throws {
        var table = table()
        _ = try table.open(identity(id: 7), context: (), now: start)
        
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try table.answer(response(id: 7, label: "other"))
        }
        #expect(table.count == 1)
    }
    
    @Test
    func `removeAll returns how many queries were open`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        _ = try table.open(identity(id: 2), context: (), now: start)
        
        #expect(table.removeAll() == 2)
        #expect(table.removeAll() == 0)
    }
    
    // MARK: Context (ADR 0035 D1)
    
    @Test
    func `An answer returns the context its query was opened with, whatever the order of the answers`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        for (id, label) in [(UInt16(1), "one"), (2, "two"), (3, "three")] {
            #expect(try table.open(identity(id: id, label: label), context: "context-\(label)", now: start))
        }
        
        #expect(try table.answer(response(id: 3, label: "three")).context == "context-three")
        #expect(try table.answer(response(id: 1, label: "one")).context == "context-one")
        #expect(table.count == 1)
        #expect(try table.answer(response(id: 2, label: "two")).context == "context-two")
        #expect(table.count == 0)
    }
    
    @Test
    func `A reused ID returns the context of the query whose question matches`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(identity(id: 7, label: "first"), context: "context-first", now: start)
        _ = try table.open(identity(id: 7, label: "second"), context: "context-second", now: start)
        
        #expect(try table.answer(response(id: 7, label: "second")).context == "context-second")
        #expect(try table.answer(response(id: 7, label: "first")).context == "context-first")
    }
    
    @Test
    func `A refused response gives no context and leaves the context for the real answer`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(identity(id: 7), context: "context-seven", now: start)
        
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try table.answer(response(id: 7, label: "evil"))
        }
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try table.answer(response(id: 8))
        }
        
        #expect(try table.answer(response(id: 7)).context == "context-seven")
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try table.answer(response(id: 7))
        }
    }
    
    @Test
    func `The context is the admitted query and its identity, as the relay keeps it`() throws {
        var table = DNSOpenQueryTable<DNSAdmittedQuery>(now: start)
        let wire = DNSWireBuilder.header(id: 9, flags: 0x0100, qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name(["example", "com"]), type: .a)
        let admitted = try DNSExchangeCheck.query(wire)
        _ = table.open(admitted.identity, context: admitted, now: start)
        
        let context = try table.answer(response(id: 9)).context
        
        #expect(context == admitted)
        #expect(context.identity.id == 9)
    }
    
    @Test
    func `An answer carries the checked response, with the bytes and the parse the identity held`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(identity(id: 4), context: "four", now: start)
        let identity = try response(id: 4)
        
        let answered = try table.answer(identity)
        
        #expect(answered.response.message == identity.message)
        #expect(try DNSMessage(wire: answered.response.wire) == answered.response.message)
    }
    
    @Test
    func `A query is open by its ID and question, whatever its context`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(identity(id: 7), context: "first", now: start)
        
        #expect(try table.isOpen(identity(id: 7)))
        #expect(try !table.isOpen(identity(id: 8)))
        #expect(try !table.isOpen(identity(id: 7, label: "other")))
        try table.answer(response(id: 7))
        #expect(try !table.isOpen(identity(id: 7)))
    }
    
    // MARK: Verdicts
    
    @Test
    func `A fresh table keeps the flow open`() {
        #expect(table().verdict(now: start) == .keepOpen)
    }
    
    @Test
    func `The oldest query times out after 5 seconds`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        _ = try table.open(identity(id: 2), context: (), now: start + .seconds(3))
        
        #expect(table.verdict(now: start + .seconds(4)) == .keepOpen)
        #expect(table.verdict(now: start + .seconds(5)) == .queryTimedOut)
    }
    
    @Test
    func `A timed-out query wins over an idle flow`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        
        #expect(table.verdict(now: start + .seconds(600)) == .queryTimedOut)
    }
    
    @Test
    func `An answered table with no traffic is idle after 30 seconds`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        try table.answer(response(id: 1))
        table.noteFrame(now: start + .seconds(1))
        
        #expect(table.verdict(now: start + .seconds(30)) == .keepOpen)
        #expect(table.verdict(now: start + .seconds(31)) == .idle)
    }
    
    @Test
    func `A complete message restarts the idle clock`() {
        var table = table()
        table.noteFrame(now: start + .seconds(25))
        
        #expect(table.verdict(now: start + .seconds(50)) == .keepOpen)
        #expect(table.verdict(now: start + .seconds(55)) == .idle)
    }
    
    @Test
    func `Only a complete message advances the idle clock`() {
        let table = table()
        
        // The relay calls noteFrame per frame, never per chunk, so a trickle of partial
        // chunks leaves lastActivity at its start and the flow goes idle on schedule.
        #expect(table.verdict(now: start + .seconds(30)) == .idle)
    }
    
    @Test
    func `A finished client with every query answered ends the flow at once`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        table.noteClientFinished()
        
        #expect(table.verdict(now: start + .seconds(1)) == .keepOpen)
        
        try table.answer(response(id: 1))
        #expect(table.verdict(now: start + .seconds(1)) == .clientFinished)
    }
    
    @Test
    func `A finished client does not end the flow while a query is open`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        table.noteClientFinished()
        
        #expect(table.verdict(now: start + .seconds(2)) == .keepOpen)
    }
    
    // MARK: Rejection limit
    
    @Test
    func `Eight rejected responses end the flow`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        
        for _ in 1...8 {
            _ = try? table.answer(response(id: 99))
        }
        
        #expect(table.verdict(now: start) == .tooManyRejections)
    }
    
    @Test
    func `Seven rejected responses leave the flow open`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        for _ in 0..<7 {
            _ = try? table.answer(response(id: 99))
        }
        
        #expect(table.verdict(now: start) == .keepOpen)
    }
    
    @Test
    func `A response that did not parse counts as a rejection`() {
        var table = table()
        for _ in 0..<DNSProxyLimits.maximumRejectedResponses {
            table.noteRejection()
        }
        
        #expect(table.verdict(now: start) == .tooManyRejections)
    }
    
    @Test
    func `The rejection limit wins over every other verdict`() throws {
        var table = table()
        _ = try table.open(identity(id: 1), context: (), now: start)
        for _ in 0..<8 {
            table.noteRejection()
        }
        
        #expect(table.verdict(now: start + .seconds(600)) == .tooManyRejections)
    }
}
