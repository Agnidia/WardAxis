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

private func aaaaIdentity(id: UInt16, label: String = "example") throws -> DNSQueryIdentity {
    try DNSExchangeCheck.query(DNSWireBuilder.header(id: id, flags: 0x0100, qd: 1) + DNSWireBuilder.question(DNSWireBuilder.name([label, "com"]), type: .aaaa)).identity
}

/// An answer to an AAAA question whose one record is `type` with `rdata`, owned by the question name.
private func aaaaQuestionResponse(id: UInt16, label: String = "example", type: DNSRecordType, rdata: [UInt8]) -> [UInt8] {
    DNSWireBuilder.header(id: id, flags: 0x8180, qd: 1, an: 1)
        + DNSWireBuilder.question(DNSWireBuilder.name([label, "com"]), type: .aaaa)
        + DNSWireBuilder.record(DNSWireBuilder.pointer(12), type: type, rdata: rdata)
}

extension DNSOpenQueryTable.Answer {
    /// The context of the query the response closed, whether or not the answer fitted.
    var context: Context {
        switch self {
        case .answered(let context, _), .unfit(let context): context
        }
    }
    
    /// The checked response, or nil for an answer that did not fit.
    var response: DNSCheckedResponse? {
        guard case .answered(_, let response) = self else { return nil }
        return response
    }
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
    
    // MARK: Drain (ADR 0037)
    
    @Test
    func `drainOpen returns the open contexts oldest first`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        for (id, label) in [(UInt16(3), "three"), (1, "one"), (2, "two")] {
            _ = try table.open(identity(id: id, label: label), context: label, now: start)
        }
        
        #expect(table.drainOpen() == ["three", "one", "two"])
    }
    
    @Test
    func `drainOpen leaves out a query that was answered`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        for (id, label) in [(UInt16(1), "one"), (2, "two"), (3, "three")] {
            _ = try table.open(identity(id: id, label: label), context: label, now: start)
        }
        try table.answer(response(id: 2, label: "two"))
        
        #expect(table.drainOpen() == ["one", "three"])
    }
    
    @Test
    func `drainOpen empties the table, and a second drain returns nothing`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(identity(id: 1), context: "one", now: start)
        _ = try table.open(identity(id: 2, label: "other"), context: "two", now: start)
        
        _ = table.drainOpen()
        
        #expect(table.count == 0)
        #expect(try !table.isOpen(identity(id: 1)))
        #expect(try !table.isOpen(identity(id: 2, label: "other")))
        #expect(table.drainOpen().isEmpty)
        #expect(table.removeAll() == 0)
    }
    
    @Test
    func `drainOpen on an empty table returns nothing`() {
        var table = DNSOpenQueryTable<String>(now: start)
        
        #expect(table.drainOpen().isEmpty)
    }
    
    @Test
    func `A drained query can no longer be answered, and the late answer counts as a rejection`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(identity(id: 7), context: "seven", now: start)
        _ = table.drainOpen()
        
        for _ in 0..<DNSProxyLimits.maximumRejectedResponses {
            #expect(throws: DNSExchangeRejection.idMismatch) {
                try table.answer(response(id: 7))
            }
        }
        
        #expect(table.verdict(now: start) == .tooManyRejections)
    }
    
    @Test
    func `drainOpen is bounded by the per-flow cap and frees the room`() throws {
        let limit = 4
        var table = DNSOpenQueryTable<Int>(now: start, inFlightLimit: limit)
        var refused = 0
        for id in 1...UInt16(limit * 3) {
            if try !table.open(identity(id: id), context: Int(id), now: start) {
                refused += 1
            }
        }
        
        #expect(table.drainOpen() == Array(1...limit))
        #expect(refused == limit * 2)
        #expect(try table.open(identity(id: 100), context: 100, now: start))
        #expect(table.count == 1)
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
        
        let answered = try #require(table.answer(identity).response)
        
        #expect(answered.message == identity.message)
        #expect(try DNSMessage(wire: answered.wire) == answered.message)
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
    
    // MARK: Answer shape (TB10)
    
    @Test
    func `A matched answer that does not fit closes its query and returns its context`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(aaaaIdentity(id: 7), context: "context-seven", now: start)
        _ = try table.open(aaaaIdentity(id: 8), context: "context-eight", now: start)
        let wrong = aaaaQuestionResponse(id: 7, type: .a, rdata: DNSWireBuilder.Sample.ipv4Address)
        
        let answer = try table.answer(DNSExchangeCheck.responseIdentity(wrong))
        
        guard case .unfit(let context) = answer else {
            Issue.record("a wrong record type was taken as an answer")
            return
        }
        #expect(context == "context-seven")
        #expect(table.count == 1)
        #expect(try !table.isOpen(aaaaIdentity(id: 7)))
        #expect(try table.isOpen(aaaaIdentity(id: 8)))
    }
    
    @Test
    func `A second answer for a query that closed as unfit matches nothing`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(aaaaIdentity(id: 7), context: "context-seven", now: start)
        let wrong = aaaaQuestionResponse(id: 7, type: .a, rdata: DNSWireBuilder.Sample.ipv4Address)
        let right = aaaaQuestionResponse(id: 7, type: .aaaa, rdata: DNSWireBuilder.Sample.ipv6Address)
        
        _ = try table.answer(DNSExchangeCheck.responseIdentity(wrong))
        
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try table.answer(DNSExchangeCheck.responseIdentity(right))
        }
    }
    
    @Test
    func `A matched answer that fits is answered with the checked response`() throws {
        var table = DNSOpenQueryTable<String>(now: start)
        _ = try table.open(aaaaIdentity(id: 7), context: "context-seven", now: start)
        let right = aaaaQuestionResponse(id: 7, type: .aaaa, rdata: DNSWireBuilder.Sample.ipv6Address)
        
        let answer = try table.answer(DNSExchangeCheck.responseIdentity(right))
        
        #expect(answer.context == "context-seven")
        #expect(answer.response?.wire == right)
        #expect(table.count == 0)
    }
    
    @Test
    func `Unfit answers do not count toward the rejection limit, and a response that matches nothing still does`() throws {
        let limit = DNSProxyLimits.maximumRejectedResponses
        var table = table()
        for id in 1...UInt16(limit + 1) {
            _ = try table.open(aaaaIdentity(id: id), context: (), now: start)
        }
        
        for id in 1...UInt16(limit + 1) {
            let wrong = aaaaQuestionResponse(id: id, type: .a, rdata: DNSWireBuilder.Sample.ipv4Address)
            guard case .unfit = try table.answer(DNSExchangeCheck.responseIdentity(wrong)) else {
                Issue.record("answer \(id) was not unfit")
                return
            }
        }
        #expect(table.count == 0)
        #expect(table.verdict(now: start) != .tooManyRejections)
        
        for _ in 1...limit {
            #expect(throws: DNSExchangeRejection.idMismatch) {
                try table.answer(DNSExchangeCheck.responseIdentity(aaaaQuestionResponse(id: 99, type: .aaaa, rdata: DNSWireBuilder.Sample.ipv6Address)))
            }
        }
        #expect(table.verdict(now: start) == .tooManyRejections)
    }
    
    @Test
    func `A wrong ID with a bad shape is an ID mismatch and counts as a rejection`() throws {
        var table = table()
        _ = try table.open(aaaaIdentity(id: 7), context: (), now: start)
        let spoof = aaaaQuestionResponse(id: 8, type: .a, rdata: DNSWireBuilder.Sample.ipv4Address)
        
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try table.answer(DNSExchangeCheck.responseIdentity(spoof))
        }
        #expect(table.count == 1)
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
