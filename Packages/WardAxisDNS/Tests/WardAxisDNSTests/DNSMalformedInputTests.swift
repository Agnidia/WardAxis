//
//  DNSMalformedInputTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder

/// A label no error text may repeat (ADR 0031 D5, N6). It sits in the fixtures
/// that decode a name before they fail.
private let canary = "zq7canary"
private let canaryBytes = Array(canary.utf8)
private let canaryName = Wire.name([canary, "example"])

struct DNSMalformedCase: Sendable, CustomTestStringConvertible {
    let name: String
    let bytes: [UInt8]
    let expected: DNSParseError
    
    var testDescription: String {
        name
    }
}

extension DNSMalformedCase {
    static let all: [DNSMalformedCase] = makeCases()
    
    private static func makeCases() -> [DNSMalformedCase] {
        var cases: [DNSMalformedCase] = []
        func add(_ name: String, _ bytes: [UInt8], _ expected: DNSParseError) {
            cases.append(DNSMalformedCase(name: name, bytes: bytes, expected: expected))
        }
        
        let root: [UInt8] = [0]
        let canaryQuestion = Wire.question(canaryName, type: .a)
        let query = Wire.header(qd: 1) + canaryQuestion
        let address = Wire.Sample.ipv4Address
        let optRecord = Wire.record(root, type: .opt, recordClass: DNSRecordClass(rawValue: 1232), ttl: 0)
        
        // A query, an opaque TXT record holding `rdata`, then an A record whose
        // owner name `owner` builds from the offset of that RDATA.
        func hiddenOwner(rdata: (_ rdataOffset: Int) -> [UInt8], owner: (_ rdataOffset: Int) -> [UInt8]) -> [UInt8] {
            var wire = Wire.header(qd: 1, an: 2) + canaryQuestion
            let rdataOffset = wire.count + 1 + Wire.recordFixedLength
            wire += Wire.record(root, type: .txt, rdata: rdata(rdataOffset))
            wire += Wire.record(owner(rdataOffset), type: .a, rdata: address)
            return wire
        }
        
        // A query and one answer record.
        func answer(_ record: [UInt8]) -> [UInt8] {
            Wire.header(qd: 1, an: 1) + canaryQuestion + record
        }
        
        // D1: length and counts, checked before any parse or allocation.
        add("empty input", [], .empty)
        add("65,536 bytes", [UInt8](repeating: 0, count: 65_536), .oversizeMessage)
        add(
            "a well-formed message of 65,536 bytes",
            Wire.header(an: 1) + Wire.record(root, type: .txt, rdata: [UInt8](repeating: 0x41, count: 65_513)),
            .oversizeMessage
        )
        add("1 byte", [0x00], .truncated)
        add("11 bytes, one short of the header", [UInt8](repeating: 0, count: 11), .truncated)
        add("QDCOUNT 1 and nothing after the header", Wire.header(qd: 1), .countExceedsLength)
        add("QDCOUNT 1 and 4 bytes, one short of the smallest question", Wire.header(qd: 1) + [0, 0, 1, 0], .countExceedsLength)
        add("ANCOUNT 1 and 10 bytes, one short of the smallest record", Wire.header(an: 1) + [UInt8](repeating: 0, count: 10), .countExceedsLength)
        add("ANCOUNT 1,024 and 20 bytes", Wire.header(an: 1024) + [UInt8](repeating: 0, count: 20), .countExceedsLength)
        add("QDCOUNT 2 with two questions", Wire.header(qd: 2) + canaryQuestion + canaryQuestion, .tooManyQuestions)
        add("QDCOUNT 65,535 and nothing after the header", Wire.header(qd: .max), .tooManyQuestions)
        add("1,025 records declared across the sections, header only", Wire.header(an: 1000, ns: 24, ar: 1), .tooManyRecords)
        add("every record count at 65,535, header only", Wire.header(qd: 1, an: .max, ns: .max, ar: .max), .tooManyRecords)
        add("1,025 complete records", Wire.minimalRecordsMessage(an: 1025, ns: 0, ar: 0), .tooManyRecords)
        
        // D1, D2: name length and pointer budget.
        add(
            "a name of 256 wire bytes",
            Wire.header(qd: 1) + Wire.question(Wire.name(Wire.fillerLabels(wireLength: 256)), type: .a),
            .nameTooLong
        )
        add(
            "a name that grows to 256 bytes through a pointer",
            {
                var wire = Wire.header(qd: 1, an: 1)
                let nameOffset = wire.count
                wire += Wire.question(Wire.name((0..<3).map { _ in String(repeating: "x", count: 63) }), type: .a)
                wire += Wire.record(Wire.name([String(repeating: "y", count: 62)], endingWith: Wire.pointer(nameOffset)), type: .a, rdata: address)
                return wire
            }(),
            .nameTooLong
        )
        add("128 chained compression pointers", Wire.pointerChainMessage(hops: DNSLimits.maximumPointerHops + 1), .nameTooLong)
        add("1,000 chained compression pointers", Wire.pointerChainMessage(hops: 1000), .nameTooLong)
        
        // D2: label types.
        add(
            "label type 01 in a question",
            Wire.header(qd: 1) + Wire.name([canary], endingWith: [0x40, 0x00]) + [0, 1, 0, 1],
            .reservedLabelType
        )
        add(
            "label type 10 in a question",
            Wire.header(qd: 1) + Wire.name([canary], endingWith: [0x80, 0x00]) + [0, 1, 0, 1],
            .reservedLabelType
        )
        add(
            "label type 10 at its highest value",
            Wire.header(qd: 1) + Wire.name([canary], endingWith: [0xBF, 0x00]) + [0, 1, 0, 1],
            .reservedLabelType
        )
        add("label type 10 in a record owner", answer(Wire.record([0x80, 0x00], type: .a, rdata: address)), .reservedLabelType)
        
        // D2: pointers go backward only.
        add("a question name that points to itself", Wire.header(qd: 1) + Wire.question(Wire.pointer(12), type: .a), .forwardPointer)
        add("a pointer to the next byte", Wire.header(qd: 1) + Wire.question(Wire.pointer(13), type: .a), .forwardPointer)
        add("a pointer to a later offset", Wire.header(qd: 1) + Wire.question(Wire.pointer(40), type: .a), .forwardPointer)
        add("a pointer to the largest offset", Wire.header(qd: 1) + Wire.question(Wire.pointer(0x3FFF), type: .a), .forwardPointer)
        add(
            "two pointers that point to each other",
            hiddenOwner(
                rdata: { Wire.pointer($0 + 2) + Wire.pointer($0) },
                owner: { Wire.pointer($0 + 2) }
            ),
            .forwardPointer
        )
        add(
            "a label run that reads back into the pointer that led to it",
            hiddenOwner(rdata: { _ in [0x3F] }, owner: { Wire.pointer($0) }),
            .forwardPointer
        )
        add(
            "a name that runs into its own pointer without a root",
            hiddenOwner(rdata: { _ in [1, 0x61] }, owner: { Wire.pointer($0) }),
            .forwardPointer
        )
        add("a pointer to offset 0, inside the header", Wire.header(qd: 1) + Wire.question(Wire.pointer(0), type: .a), .invalidPointer)
        add("a pointer to offset 11, the last header byte", Wire.header(qd: 1) + Wire.question(Wire.pointer(11), type: .a), .invalidPointer)
        add("a record owner that points into the header", answer(Wire.record(Wire.pointer(4), type: .a, rdata: address)), .invalidPointer)
        
        // D3: strict RDLENGTH.
        add("A with RDLENGTH 5", answer(Wire.record(root, type: .a, rdata: address + [9])), .invalidRDataLength)
        add("A with RDLENGTH 3", answer(Wire.record(root, type: .a, rdata: [192, 0, 2])), .invalidRDataLength)
        add("A with RDLENGTH 0", answer(Wire.record(root, type: .a)), .invalidRDataLength)
        add(
            "A in class CH with RDLENGTH 5",
            answer(Wire.record(root, type: .a, recordClass: DNSRecordClass(rawValue: 3), rdata: address + [9])),
            .invalidRDataLength
        )
        add(
            "AAAA in class ANY with RDLENGTH 4",
            answer(Wire.record(root, type: .aaaa, recordClass: .any, rdata: address)),
            .invalidRDataLength
        )
        add("AAAA with RDLENGTH 4", answer(Wire.record(root, type: .aaaa, rdata: address)), .invalidRDataLength)
        add("AAAA with RDLENGTH 17", answer(Wire.record(root, type: .aaaa, rdata: Wire.Sample.ipv6Address + [9])), .invalidRDataLength)
        add(
            "a CNAME whose name ends before RDLENGTH",
            answer(Wire.record(root, type: .cname, rdata: Wire.name([canary]) + [0, 0])),
            .invalidRDataLength
        )
        add(
            "an NS whose name ends before RDLENGTH",
            answer(Wire.record(root, type: .ns, rdata: Wire.name([canary]) + [0])),
            .invalidRDataLength
        )
        add(
            "a CNAME whose name overruns RDLENGTH",
            answer(Wire.record(root, type: .cname, rdata: Wire.name([canary]), rdlength: 5)),
            .invalidRDataLength
        )
        add(
            "a PTR whose name overruns RDLENGTH",
            answer(Wire.record(root, type: .ptr, rdata: Wire.name([canary]), rdlength: 1)),
            .invalidRDataLength
        )
        
        // D3: every read is bounds-checked.
        add("RDLENGTH past the end of the message", answer(Wire.record(root, type: .txt, rdata: [1, 2], rdlength: 10)), .truncated)
        add("RDLENGTH 65,535 on a 2-byte RDATA", answer(Wire.record(root, type: .txt, rdata: [1, 2], rdlength: .max)), .truncated)
        add(
            "a CNAME name that runs past the end of the message",
            answer(Wire.record(root, type: .cname, rdata: [9] + canaryBytes.prefix(2))),
            .truncated
        )
        add(
            "a question name that runs past the end of the message",
            Wire.header(qd: 1) + [9] + canaryBytes.prefix(5),
            .truncated
        )
        add("a question with no class", Wire.header(qd: 1) + Wire.name([canary]) + [0, 1], .truncated)
        add("a record cut inside its fixed fields", Wire.header(an: 1) + [1, 0x61, 0] + [UInt8](repeating: 0, count: 8), .truncated)
        
        // D3: OPT placement.
        add("OPT in the answer section", Wire.header(qd: 1, an: 1) + canaryQuestion + optRecord, .misplacedOPT)
        add("OPT in the authority section", Wire.header(qd: 1, ns: 1) + canaryQuestion + optRecord, .misplacedOPT)
        add(
            "OPT with a non-root owner",
            Wire.header(qd: 1, ar: 1) + canaryQuestion + Wire.record(Wire.name([canary]), type: .opt, ttl: 0),
            .misplacedOPT
        )
        add("OPT as the question type", Wire.header(qd: 1) + Wire.question(canaryName, type: .opt), .misplacedOPT)
        add("two OPT records", Wire.header(qd: 1, ar: 2) + canaryQuestion + optRecord + optRecord, .duplicateOPT)
        
        // D3: no data after the declared sections.
        add("one extra byte after a query", query + [0x00], .trailingBytes)
        add(
            "one extra byte after the last record",
            Wire.header(qd: 1, an: 1) + canaryQuestion + Wire.record(Wire.pointer(12), type: .a, rdata: address) + [0xFF],
            .trailingBytes
        )
        add(
            "a record the header does not count",
            Wire.header(qd: 1) + canaryQuestion + Wire.record(Wire.pointer(12), type: .a, rdata: address),
            .trailingBytes
        )
        add("65,535 zero bytes: counts of 0 leave the rest as trailing data", [UInt8](repeating: 0, count: 65_535), .trailingBytes)
        
        return cases
    }
}

/// ADR 0031 D1-D4: one case per reachable error, plus the guarantee that a new error gets a case.
@Suite("DNS malformed input")
struct DNSMalformedInputTests {
    @Test(arguments: DNSMalformedCase.all)
    func `A malformed message gives its typed error`(testCase: DNSMalformedCase) {
        let viaEntry = DNSFuzzEntry.parse(testCase.bytes)
        #expect(viaEntry == .failure(testCase.expected))
        
        do {
            _ = try DNSMessage(wire: testCase.bytes)
            Issue.record("parsed a malformed message: \(testCase.name)")
        } catch {
            #expect(error == testCase.expected)
        }
        
        let viaBuffer = testCase.bytes.withUnsafeBytes { DNSFuzzEntry.parse($0) }
        #expect(viaBuffer == .failure(testCase.expected))
    }
    
    @Test
    func `Every parse error has at least one case that produces it`() {
        let produced = DNSMalformedCase.all.compactMap { testCase -> DNSParseError? in
            if case .failure(let error) = DNSFuzzEntry.parse(testCase.bytes) {
                return error
            }
            return nil
        }
        
        let missing = DNSParseError.allCases.filter { !produced.contains($0) }
        
        #expect(missing.isEmpty, "no malformed case reaches \(missing)")
    }
    
    @Test
    func `No error text holds a byte of the message`() {
        let carriers = DNSMalformedCase.all.filter { $0.bytes.firstRange(of: canaryBytes) != nil }
        // The fixtures must carry the canary, or the check below proves nothing.
        #expect(carriers.count >= 15)
        
        for testCase in carriers {
            guard case .failure(let error) = DNSFuzzEntry.parse(testCase.bytes) else {
                Issue.record("parsed a malformed message: \(testCase.name)")
                continue
            }
            let texts = [String(describing: error), String(reflecting: error), "\(error)"]
            for text in texts {
                #expect(!text.contains(canary), "the error text for \(testCase.name) repeats a label")
                #expect(!text.contains("example"), "the error text for \(testCase.name) repeats a label")
            }
        }
    }
    
    @Test
    func `Every error text is the bare case name`() {
        // A payload would show up as parentheses in the description (D5).
        for error in DNSParseError.allCases {
            #expect(!String(describing: error).contains("("))
        }
    }
    
    @Test
    func `The pointer fixtures parse once they are well-formed`() throws {
        // The same shapes as the pointer cases, with a legal target: the errors come from the shape, not the scaffold.
        var wire = Wire.header(qd: 1, an: 2) + Wire.question(canaryName, type: .a)
        let rdataOffset = wire.count + 1 + Wire.recordFixedLength
        wire += Wire.record([0], type: .txt, rdata: [1, 0x61, 0])
        wire += Wire.record(Wire.pointer(rdataOffset), type: .a, rdata: Wire.Sample.ipv4Address)
        
        let message = try DNSMessage(wire: wire)
        
        #expect(message.answers[1].name == Wire.dnsName("a"))
    }
}
