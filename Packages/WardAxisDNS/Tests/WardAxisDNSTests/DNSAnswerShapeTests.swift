//
//  DNSAnswerShapeTests.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder

private let responseFlags: UInt16 = 0x8180

/// A name from dotted text, every label written out. An empty string is the root.
private func name(_ dotted: String) -> [UInt8] {
    Wire.name(dotted.split(separator: ".").map(String.init))
}

private func aRecord(_ owner: String) -> [UInt8] {
    Wire.record(name(owner), type: .a, rdata: Wire.Sample.ipv4Address)
}

private func aaaaRecord(_ owner: String, address: [UInt8] = Wire.Sample.ipv6Address) -> [UInt8] {
    Wire.record(name(owner), type: .aaaa, rdata: address)
}

private func cnameRecord(_ owner: String, to target: String) -> [UInt8] {
    Wire.record(name(owner), type: .cname, rdata: name(target))
}

private func dnameRecord(_ owner: String, to target: String) -> [UInt8] {
    Wire.record(name(owner), type: .dname, rdata: name(target))
}

private func txtRecord(_ owner: String) -> [UInt8] {
    Wire.record(name(owner), type: .txt, rdata: Wire.Sample.txtRData)
}

/// The RDATA is opaque to the parser: the covered type, then filler where the signature would be.
private func rrsigRecord(_ owner: String, covering type: DNSRecordType) -> [UInt8] {
    Wire.record(name(owner), type: .rrsig, rdata: Wire.be16(type.rawValue) + [UInt8](repeating: 0xAB, count: 24))
}

private func message(
    asking question: String,
    type: DNSRecordType,
    answers: [[UInt8]] = [],
    authorities: [[UInt8]] = [],
    additionals: [[UInt8]] = [],
    flags: UInt16 = responseFlags
) -> [UInt8] {
    Wire.header(
        flags: flags,
        qd: 1,
        an: UInt16(answers.count),
        ns: UInt16(authorities.count),
        ar: UInt16(additionals.count)
    )
        + Wire.question(name(question), type: type)
        + Array((answers + authorities + additionals).joined())
}

struct ShapeCase: Sendable, CustomTestStringConvertible {
    let name: String
    let wire: [UInt8]
    
    var testDescription: String {
        name
    }
}

private let accepted: [ShapeCase] = [
    ShapeCase(name: "AAAA records for an AAAA question", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aaaaRecord("www.example.com"), aaaaRecord("www.example.com", address: Wire.Sample.ipv6Address.reversed())
    ])),
    ShapeCase(name: "A records for an A question", wire: message(asking: "www.example.com", type: .a, answers: [
        aRecord("www.example.com"), aRecord("www.example.com")
    ])),
    ShapeCase(name: "a two-hop CNAME chain ending in AAAA", wire: message(asking: "a.example.com", type: .aaaa, answers: [
        cnameRecord("a.example.com", to: "b.example.net"),
        cnameRecord("b.example.net", to: "c.example.org"),
        aaaaRecord("c.example.org")
    ])),
    ShapeCase(name: "a three-hop CNAME chain ending in A", wire: message(asking: "a.test", type: .a, answers: [
        cnameRecord("a.test", to: "b.test"),
        cnameRecord("b.test", to: "c.test"),
        cnameRecord("c.test", to: "d.test"),
        aRecord("d.test")
    ])),
    ShapeCase(name: "CNAME records in reverse order", wire: message(asking: "a.test", type: .aaaa, answers: [
        aaaaRecord("c.test"),
        cnameRecord("b.test", to: "c.test"),
        cnameRecord("a.test", to: "b.test")
    ])),
    ShapeCase(name: "an owner whose case differs from the question (0x20)", wire: message(asking: "WwW.ExAmPlE.com", type: .aaaa, answers: [
        aaaaRecord("www.example.com")
    ])),
    ShapeCase(name: "a CNAME target whose case differs from the next owner", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        cnameRecord("WWW.example.COM", to: "CDN.Example.NET"),
        aaaaRecord("cdn.example.net")
    ])),
    ShapeCase(name: "a DNAME, its synthesized CNAME and the AAAA at the target", wire: message(asking: "a.example.com", type: .aaaa, answers: [
        dnameRecord("example.com", to: "example.net"),
        cnameRecord("a.example.com", to: "a.example.net"),
        aaaaRecord("a.example.net")
    ])),
    ShapeCase(name: "a DNAME owner whose case differs from the question", wire: message(asking: "a.example.com", type: .aaaa, answers: [
        dnameRecord("EXAMPLE.com", to: "example.net"),
        cnameRecord("a.example.com", to: "a.example.net"),
        aaaaRecord("a.example.net")
    ])),
    ShapeCase(name: "a DNAME that covers a name further down the chain", wire: message(asking: "www.example.org", type: .aaaa, answers: [
        cnameRecord("www.example.org", to: "host.example.com"),
        dnameRecord("example.com", to: "example.net"),
        cnameRecord("host.example.com", to: "host.example.net"),
        aaaaRecord("host.example.net")
    ])),
    ShapeCase(name: "a DNAME owned by the question name itself", wire: message(asking: "example.com", type: .aaaa, answers: [
        dnameRecord("example.com", to: "example.net")
    ])),
    ShapeCase(name: "an RRSIG over the AAAA, as with the DO bit", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aaaaRecord("www.example.com"), rrsigRecord("www.example.com", covering: .aaaa)
    ])),
    ShapeCase(name: "an RRSIG over a CNAME", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        cnameRecord("www.example.com", to: "cdn.example.net"),
        rrsigRecord("www.example.com", covering: .cname),
        aaaaRecord("cdn.example.net"),
        rrsigRecord("cdn.example.net", covering: .aaaa)
    ])),
    ShapeCase(name: "an RRSIG over an accepted DNAME", wire: message(asking: "a.example.com", type: .aaaa, answers: [
        dnameRecord("example.com", to: "example.net"),
        rrsigRecord("example.com", covering: .dname),
        cnameRecord("a.example.com", to: "a.example.net"),
        aaaaRecord("a.example.net")
    ])),
    ShapeCase(name: "NODATA: no error and no answers", wire: message(asking: "www.example.com", type: .aaaa)),
    ShapeCase(name: "NXDOMAIN with a CNAME", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        cnameRecord("www.example.com", to: "gone.example.net")
    ], flags: 0x8183)),
    ShapeCase(name: "a DNS64 synthesized AAAA", wire: message(asking: "ipv4only.example", type: .aaaa, answers: [
        aaaaRecord("ipv4only.example", address: [0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0, 0xC0, 0x00, 0x02, 0x01])
    ])),
    ShapeCase(name: "any record in the authority and additional sections", wire: message(
        asking: "www.example.com",
        type: .aaaa,
        answers: [aaaaRecord("www.example.com")],
        authorities: [txtRecord("elsewhere.test"), aRecord("ns.elsewhere.test")],
        additionals: [aRecord("other.example.net"), aaaaRecord("unrelated.test")]
    )),
    ShapeCase(name: "a CNAME loop with an AAAA at one of its names", wire: message(asking: "a.test", type: .aaaa, answers: [
        cnameRecord("a.test", to: "b.test"),
        cnameRecord("b.test", to: "a.test"),
        aaaaRecord("a.test")
    ])),
    ShapeCase(name: "a CNAME that points at itself", wire: message(asking: "a.test", type: .a, answers: [
        cnameRecord("a.test", to: "a.test"),
        aRecord("a.test")
    ])),
    ShapeCase(name: "20 chained CNAMEs and the AAAA at the end", wire: message(
        asking: "h0.test",
        type: .aaaa,
        answers: (0..<20).map { cnameRecord("h\($0).test", to: "h\($0 + 1).test") } + [aaaaRecord("h20.test")]
    )),
    ShapeCase(name: "20 chained CNAMEs in reverse order", wire: message(
        asking: "h0.test",
        type: .aaaa,
        answers: [aaaaRecord("h20.test")] + (0..<20).reversed().map { cnameRecord("h\($0).test", to: "h\($0 + 1).test") }
    ))
]

private let rejected: [ShapeCase] = [
    ShapeCase(name: "an A record in an AAAA answer", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aRecord("www.example.com")
    ])),
    ShapeCase(name: "an A record among AAAA records", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aaaaRecord("www.example.com"), aRecord("www.example.com")
    ])),
    ShapeCase(name: "an AAAA record in an A answer", wire: message(asking: "www.example.com", type: .a, answers: [
        aaaaRecord("www.example.com")
    ])),
    ShapeCase(name: "an AAAA record for an unrelated owner", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aaaaRecord("www.evil.test")
    ])),
    ShapeCase(name: "an AAAA record for a parent of the question", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aaaaRecord("example.com")
    ])),
    ShapeCase(name: "a CNAME whose owner is outside the chain, and an AAAA at its target", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        cnameRecord("other.example.com", to: "target.evil.test"),
        aaaaRecord("target.evil.test")
    ])),
    ShapeCase(name: "an AAAA at the end of a chain that a stray CNAME made", wire: message(asking: "a.test", type: .aaaa, answers: [
        cnameRecord("a.test", to: "b.test"),
        aaaaRecord("b.test"),
        cnameRecord("x.test", to: "y.test"),
        aaaaRecord("y.test")
    ])),
    ShapeCase(name: "a TXT record in an A answer", wire: message(asking: "www.example.com", type: .a, answers: [
        aRecord("www.example.com"), txtRecord("www.example.com")
    ])),
    ShapeCase(name: "a TXT record in an AAAA answer", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        txtRecord("www.example.com")
    ])),
    ShapeCase(name: "a DNAME whose owner is not an ancestor", wire: message(asking: "a.example.com", type: .aaaa, answers: [
        dnameRecord("example.org", to: "example.net"),
        aaaaRecord("a.example.com")
    ])),
    ShapeCase(name: "a DNAME below the question name", wire: message(asking: "example.com", type: .aaaa, answers: [
        dnameRecord("a.example.com", to: "example.net")
    ])),
    ShapeCase(name: "a DNAME of example.com does not cover evil-example.com (label boundary)", wire: message(asking: "evil-example.com", type: .aaaa, answers: [
        dnameRecord("example.com", to: "evil.test"),
        aaaaRecord("evil-example.com")
    ])),
    ShapeCase(name: "a DNAME that is a suffix inside a label, not a parent", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        dnameRecord("ample.com", to: "evil.test"),
        aaaaRecord("www.example.com")
    ])),
    ShapeCase(name: "a root-owned DNAME", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        dnameRecord("", to: "evil.test"),
        aaaaRecord("www.example.com")
    ])),
    ShapeCase(name: "an RRSIG for an unrelated owner", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aaaaRecord("www.example.com"), rrsigRecord("www.evil.test", covering: .aaaa)
    ])),
    ShapeCase(name: "an RRSIG owned by a DNAME owner that covers nothing", wire: message(asking: "a.example.com", type: .aaaa, answers: [
        aaaaRecord("a.example.com"), rrsigRecord("example.org", covering: .dname)
    ])),
    ShapeCase(name: "an RRSIG at the root", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aaaaRecord("www.example.com"), rrsigRecord("", covering: .aaaa)
    ])),
    ShapeCase(name: "an NS record in the answer section", wire: message(asking: "www.example.com", type: .a, answers: [
        Wire.record(name("www.example.com"), type: .ns, rdata: name("ns.example.com"))
    ])),
    ShapeCase(name: "a good answer followed by one wrong record", wire: message(asking: "www.example.com", type: .aaaa, answers: [
        aaaaRecord("www.example.com"), aaaaRecord("www.example.com"), aaaaRecord("www.example.com"), aRecord("www.example.com")
    ]))
]

/// TB10: the ID and the question prove a response belongs to its query, not that its answers
/// belong to the question. An A or AAAA answer is checked before it is forwarded or cached.
@Suite("DNS answer shape")
struct DNSAnswerShapeTests {
    // MARK: Accepted
    
    @Test(arguments: accepted)
    func `A response whose answers fit the question is accepted`(testCase: ShapeCase) throws {
        _ = try checked(testCase.wire)
    }
    
    @Test(arguments: accepted)
    func `An accepted response also matches the query that asked it`(testCase: ShapeCase) throws {
        let checked = try DNSExchangeCheck.response(testCase.wire, to: queryIdentity(asking: testCase.wire))
        
        #expect(checked.wire == testCase.wire)
    }
    
    // MARK: Rejected
    
    @Test(arguments: rejected)
    func `A response with an answer that does not fit the question is refused`(testCase: ShapeCase) {
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try checked(testCase.wire)
        }
    }
    
    @Test(arguments: rejected)
    func `A refused shape is refused on every path that matches a response to its query`(testCase: ShapeCase) throws {
        let identity = try queryIdentity(asking: testCase.wire)
        
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try DNSExchangeCheck.response(testCase.wire, to: identity)
        }
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try DNSExchangeCheck.response(testCase.wire, among: [identity])
        }
    }
    
    @Test
    func `The rejection name is fixed and repeats no name from the message`() throws {
        let canary = "zq7canary"
        let wire = message(asking: "\(canary).example", type: .aaaa, answers: [aaaaRecord("\(canary).evil")])
        let identity = try queryIdentity(asking: wire)
        
        do {
            _ = try DNSExchangeCheck.response(wire, to: identity)
            Issue.record("an unrelated owner was accepted")
        } catch {
            #expect(error == .unexpectedAnswer)
            #expect(error.logName == "unexpectedAnswer")
            #expect(!String(describing: error).contains(canary))
        }
    }
    
    // MARK: Order of the checks
    
    @Test(arguments: rejected)
    func `A wrong ID is an ID mismatch whatever the answers hold`(testCase: ShapeCase) throws {
        let other = try queryIdentity(asking: testCase.wire, id: 0x4321)
        
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try DNSExchangeCheck.response(testCase.wire, to: other)
        }
        #expect(throws: DNSExchangeRejection.idMismatch) {
            try DNSExchangeCheck.response(testCase.wire, among: [other])
        }
    }
    
    @Test
    func `A wrong question is a question mismatch whatever the answers hold`() throws {
        let wire = message(asking: "www.example.com", type: .aaaa, answers: [aRecord("www.example.com")])
        let other = try queryIdentity(asking: message(asking: "www.other.test", type: .aaaa))
        
        #expect(throws: DNSExchangeRejection.questionMismatch) {
            try DNSExchangeCheck.response(wire, to: other)
        }
    }
    
    @Test
    func `The identity of a response does not read its answers, so a stream can tell a mismatch from a misfit`() throws {
        let wire = message(asking: "www.example.com", type: .aaaa, answers: [aRecord("www.example.com")])
        
        _ = try DNSExchangeCheck.responseIdentity(wire)
    }
    
    @Test
    func `A message that is not a response is refused as such, before its answers are read`() {
        let wire = message(asking: "www.example.com", type: .aaaa, answers: [aRecord("www.example.com")], flags: 0x0100)
        
        #expect(throws: DNSExchangeRejection.notAResponse) {
            try DNSExchangeCheck.responseIdentity(wire)
        }
    }
    
    // MARK: Bounds
    
    @Test
    func `A CNAME loop with the most records the parser allows still ends`() throws {
        let hops = DNSLimits.maximumRecordCount - 1
        let loop = (0..<hops).map { cnameRecord("h\($0).test", to: "h\(($0 + 1) % hops).test") }
        let wire = message(asking: "h0.test", type: .aaaa, answers: loop + [aaaaRecord("h0.test")])
        
        _ = try checked(wire)
    }
    
    @Test
    func `The shape check has no alias cap of its own: that is the policy layer's`() throws {
        let hops = 200
        let wire = message(
            asking: "h0.test",
            type: .aaaa,
            answers: (0..<hops).map { cnameRecord("h\($0).test", to: "h\($0 + 1).test") } + [aaaaRecord("h\(hops).test")]
        )
        
        _ = try checked(wire)
    }
    
    @Test
    func `The most expensive answer the parser allows is accepted when its one DNAME covers the chain`() throws {
        let wire = deepChainResponse(cnames: 1020, dnameOwner: .sharedSuffixTail)
        
        let response = try checked(wire)
        
        #expect(response.message.answers.count == 1022)
    }
    
    @Test
    func `The most expensive answer the parser allows is refused when its DNAME covers nothing`() {
        let wire = deepChainResponse(cnames: 1020, dnameOwner: .unrelated)
        
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try checked(wire)
        }
    }
    
    @Test
    func `The deepest chain without a DNAME is accepted`() throws {
        _ = try checked(deepChainResponse(cnames: 1020, dnameOwner: nil))
    }
    
    @Test
    func `A DNAME with the same length as a chain suffix but other bytes does not cover it`() {
        let wire = message(asking: "a.example.com", type: .aaaa, answers: [
            dnameRecord("a.example.org", to: "example.net"),
            aaaaRecord("a.example.com")
        ])
        
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try checked(wire)
        }
    }
    
    @Test
    func `As many DNAME records as the alias cap are accepted`() throws {
        let dnames = (0..<DNSProxyLimits.maximumAliases).map { _ in dnameRecord("example.com", to: "example.net") }
        
        _ = try checked(message(asking: "a.example.com", type: .aaaa, answers: dnames))
    }
    
    @Test
    func `One DNAME record over the alias cap is refused, even when each one covers the chain`() {
        let dnames = (0...DNSProxyLimits.maximumAliases).map { _ in dnameRecord("example.com", to: "example.net") }
        
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try checked(message(asking: "a.example.com", type: .aaaa, answers: dnames))
        }
    }
    
    @Test
    func `The DNAME cap applies to A questions too`() {
        let dnames = (0...DNSProxyLimits.maximumAliases).map { _ in dnameRecord("example.com", to: "example.net") }
        
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try checked(message(asking: "a.example.com", type: .a, answers: dnames))
        }
    }
    
    // MARK: Class
    
    private static let chaosClass = DNSRecordClass(rawValue: 3)
    
    @Test
    func `An AAAA record of another class at the question name is refused`() {
        let wire = message(asking: "www.example.com", type: .aaaa, answers: [
            Wire.record(name("www.example.com"), type: .aaaa, recordClass: Self.chaosClass, rdata: Wire.Sample.ipv6Address)
        ])
        
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try checked(wire)
        }
    }
    
    @Test
    func `A record of another class is refused as a CNAME, a DNAME and an RRSIG`() {
        let other = Self.chaosClass
        let wrongClass: [[UInt8]] = [
            Wire.record(name("www.example.com"), type: .cname, recordClass: other, rdata: name("cdn.example.net")),
            Wire.record(name("example.com"), type: .dname, recordClass: other, rdata: name("example.net")),
            Wire.record(name("www.example.com"), type: .rrsig, recordClass: other, rdata: Wire.be16(DNSRecordType.aaaa.rawValue) + [UInt8](repeating: 0xAB, count: 24))
        ]
        for record in wrongClass {
            let wire = message(asking: "www.example.com", type: .aaaa, answers: [aaaaRecord("www.example.com"), record])
            
            #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
                try checked(wire)
            }
        }
    }
    
    @Test
    func `A record of the right class among wrong ones does not save the answer`() {
        let wire = message(asking: "www.example.com", type: .aaaa, answers: [
            aaaaRecord("www.example.com"),
            Wire.record(name("www.example.com"), type: .aaaa, recordClass: Self.chaosClass, rdata: Wire.Sample.ipv6Address)
        ])
        
        #expect(throws: DNSExchangeRejection.unexpectedAnswer) {
            try checked(wire)
        }
    }
    
    // MARK: Unchanged scope
    
    @Test(arguments: [DNSRecordType.mx, .txt, .ns, .https, .any])
    func `A question of another type keeps the answers it always accepted`(type: DNSRecordType) throws {
        let wire = message(asking: "www.example.com", type: type, answers: [aRecord("unrelated.test"), txtRecord("www.example.com")])
        
        _ = try checked(wire)
    }
    
    @Test
    func `An MX question with an A record in the answer section is still accepted`() throws {
        _ = try checked(message(asking: "example.com", type: .mx, answers: [aRecord("example.com")]))
    }
    
    @Test
    func `A TXT question with an A record in the answer section is still accepted`() throws {
        _ = try checked(message(asking: "example.com", type: .txt, answers: [aRecord("example.com")]))
    }
}

private enum DeepDNAMEOwner {
    /// The last ten labels of the suffix every chain name shares: an ancestor of the whole chain.
    case sharedSuffixTail
    /// A name that is on no chain name's path.
    case unrelated
}

/// The costliest A/AAAA answer the parser admits: a CNAME chain of `cnames` distinct names, each of
/// 127 labels (one 2-byte label, then 125 one-byte labels written once and pointed at), and an
/// AAAA at its end, with at most one DNAME.
private func deepChainResponse(cnames: Int, dnameOwner: DeepDNAMEOwner?) -> [UInt8] {
    let suffixStart = 12 + 3
    func head(_ index: Int) -> [UInt8] {
        [2, UInt8(0x80 + index / 64), UInt8(0x80 + index % 64)]
    }
    func chainName(_ index: Int) -> [UInt8] {
        head(index) + Wire.pointer(suffixStart)
    }
    var wire = Wire.header(flags: responseFlags, qd: 1, an: UInt16(cnames + 1 + (dnameOwner == nil ? 0 : 1)))
    // A label no chain name uses, so the question is the start of the chain and no other name.
    let questionHead = head(1023)
    wire += questionHead
    for _ in 0..<125 {
        wire += [1, 0x61]
    }
    wire += [0]
    wire += Wire.be16(DNSRecordType.aaaa.rawValue) + Wire.be16(DNSRecordClass.internet.rawValue)
    for index in 0..<cnames {
        let owner = index == 0 ? questionHead + Wire.pointer(suffixStart) : chainName(index - 1)
        wire += Wire.record(owner, type: .cname, rdata: chainName(index))
    }
    switch dnameOwner {
    case .sharedSuffixTail:
        wire += Wire.record(Wire.pointer(suffixStart + 2 * 115), type: .dname, rdata: [1, 0x62, 0])
    case .unrelated:
        wire += Wire.record(Wire.name(["b"]), type: .dname, rdata: [1, 0x63, 0])
    case nil:
        break
    }
    wire += Wire.record(chainName(cnames - 1), type: .aaaa, rdata: Wire.Sample.ipv6Address)
    return wire
}

/// The identity of the query a `response` answers: the same ID and the same question, case kept.
private func queryIdentity(asking response: [UInt8], id: UInt16 = 0x1234) throws -> DNSQueryIdentity {
    // Taken from the parse, not rebuilt from text, so a label of raw bytes survives.
    try DNSQueryIdentity(id: id, question: #require(DNSMessage(wire: response).question))
}

/// The response as the one query it answers sees it: ID, question and shape.
@discardableResult
private func checked(_ wire: [UInt8]) throws -> DNSCheckedResponse {
    try DNSExchangeCheck.response(wire, to: queryIdentity(asking: wire))
}
