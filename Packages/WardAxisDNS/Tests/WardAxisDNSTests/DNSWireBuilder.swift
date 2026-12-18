//
//  DNSWireBuilder.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

@testable import WardAxisDNS

/// Encodes wire messages for tests. It does no validation: a test can write
/// an RDLENGTH that disagrees with the RDATA, or a pointer to anywhere.
enum DNSWireBuilder {
    /// Bytes after a record's owner name: type, class, TTL and RDLENGTH.
    static let recordFixedLength = 10
    
    static func be16(_ value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(value & 0xFF)]
    }
    
    static func be32(_ value: UInt32) -> [UInt8] {
        be16(UInt16(value >> 16)) + be16(UInt16(value & 0xFFFF))
    }
    
    static func header(
        id: UInt16 = 0x1234,
        flags: UInt16 = 0x0100,
        qd: UInt16 = 0,
        an: UInt16 = 0,
        ns: UInt16 = 0,
        ar: UInt16 = 0
    ) -> [UInt8] {
        [id, flags, qd, an, ns, ar].flatMap(be16)
    }
    
    /// Labels with no compression. `terminator` is the root octet by default, or a pointer.
    static func name(_ labels: [String], endingWith terminator: [UInt8] = [0]) -> [UInt8] {
        labels.flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + terminator
    }
    
    static func pointer(_ offset: Int) -> [UInt8] {
        [0xC0 | UInt8(offset >> 8), UInt8(offset & 0xFF)]
    }
    
    static func question(_ name: [UInt8], type: DNSRecordType, recordClass: DNSRecordClass = .internet) -> [UInt8] {
        name + be16(type.rawValue) + be16(recordClass.rawValue)
    }
    
    /// A standard query of one question; `additionalCount` counts the records the caller appends.
    static func query(
        id: UInt16 = 0x1234,
        flags: UInt16 = 0x0100,
        name: [UInt8] = name(["example", "com"]),
        type: DNSRecordType = .a,
        recordClass: DNSRecordClass = .internet,
        additionalCount: UInt16 = 0
    ) -> [UInt8] {
        header(id: id, flags: flags, qd: 1, ar: additionalCount) + question(name, type: type, recordClass: recordClass)
    }
    
    /// `rdlength` overrides the length computed from `rdata`.
    static func record(
        _ owner: [UInt8],
        type: DNSRecordType,
        recordClass: DNSRecordClass = .internet,
        ttl: UInt32 = 60,
        rdata: [UInt8] = [],
        rdlength: UInt16? = nil
    ) -> [UInt8] {
        owner + be16(type.rawValue) + be16(recordClass.rawValue) + be32(ttl) + be16(rdlength ?? UInt16(rdata.count)) + rdata
    }
    
    /// The name the parser should decode from `name(_:)`.
    static func dnsName(_ labels: String...) -> DNSName {
        DNSName(labels: labels.map { Array($0.utf8) })
    }
    
    /// Filler labels that add up to `wireLength` bytes on the wire, root octet included.
    static func fillerLabels(wireLength: Int) -> [String] {
        var remaining = wireLength - 1
        var labels: [String] = []
        while remaining > 0 {
            let chunk = min(64, remaining)
            precondition(chunk >= 2, "a label needs a length octet and one byte")
            labels.append(String(repeating: "x", count: chunk - 1))
            remaining -= chunk
        }
        return labels
    }
    
    /// Empty TXT records with a root owner: the smallest record the parser accepts.
    static func minimalRecordsMessage(an: Int, ns: Int, ar: Int) -> [UInt8] {
        let empty = record([0], type: .txt)
        let records = [[UInt8]](repeating: empty, count: an + ns + ar)
        return header(an: UInt16(an), ns: UInt16(ns), ar: UInt16(ar)) + Array(records.joined())
    }
    
    /// One question for `a`, a TXT record whose RDATA holds `hops - 1` pointers
    /// chained backward, and an A record whose owner points at the last one.
    /// The owner name therefore follows exactly `hops` pointers. The pointers
    /// sit in opaque RDATA, where the parser never reads them as names.
    static func pointerChainMessage(hops: Int) -> [UInt8] {
        precondition(hops >= 1)
        var wire = header(qd: 1, an: 2)
        let nameOffset = wire.count
        wire += question(name(["a"]), type: .a)
        let chainOffset = wire.count + 1 + recordFixedLength
        var chain: [UInt8] = []
        for index in 0..<hops - 1 {
            chain += pointer(index == 0 ? nameOffset : chainOffset + 2 * (index - 1))
        }
        wire += record([0], type: .txt, rdata: chain)
        let last = hops == 1 ? nameOffset : chainOffset + 2 * (hops - 2)
        wire += record(pointer(last), type: .a, rdata: Sample.ipv4Address)
        return wire
    }
}

/// Valid messages shaped like real traffic. The golden tests assert on them
/// and the fuzz pass mutates them.
extension DNSWireBuilder {
    enum Sample {
        static let ipv4Address: [UInt8] = [192, 0, 2, 1]
        static let ipv6Address: [UInt8] = [0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x01]
        static let ipv4Value: UInt32 = 0xC0000201
        static let ipv6Value: UInt128 = 0x20010DB8000000000000000000000001
        
        static let aQuery: [UInt8] = header(qd: 1) + question(name(["example", "com"]), type: .a)
        
        static let rootNSQuery: [UInt8] = header(qd: 1) + question(name([]), type: .ns)
        
        /// www.example.com AAAA: two CNAMEs whose RDATA ends in a pointer, an AAAA owner that is a pointer.
        static let cnameChainResponse: [UInt8] = {
            var wire = header(flags: 0x8180, qd: 1, an: 3)
            let wwwOffset = wire.count
            wire += question(name(["www", "example", "com"]), type: .aaaa)
            let exampleOffset = wwwOffset + 4
            let edgeOffset = wire.count + 2 + recordFixedLength
            wire += record(pointer(wwwOffset), type: .cname, ttl: 300, rdata: name(["edge"], endingWith: pointer(exampleOffset)))
            let cdnOffset = wire.count + 2 + recordFixedLength
            wire += record(pointer(edgeOffset), type: .cname, ttl: 120, rdata: name(["cdn"], endingWith: pointer(exampleOffset)))
            wire += record(pointer(cdnOffset), type: .aaaa, ttl: 60, rdata: ipv6Address)
            return wire
        }()
        
        /// example.com NS, answered by two authoritative servers named through pointers.
        static let nsResponse: [UInt8] = {
            var wire = header(flags: 0x8400, qd: 1, an: 2)
            let exampleOffset = wire.count
            wire += question(name(["example", "com"]), type: .ns)
            wire += record(pointer(exampleOffset), type: .ns, ttl: 86_400, rdata: name(["ns1"], endingWith: pointer(exampleOffset)))
            wire += record(pointer(exampleOffset), type: .ns, ttl: 86_400, rdata: name(["ns2"], endingWith: pointer(exampleOffset)))
            return wire
        }()
        
        /// a.example.com AAAA: a DNAME at example.com, the CNAME a resolver synthesizes from it, and the AAAA at the target.
        static let dnameResponse: [UInt8] = {
            var wire = header(flags: 0x8180, qd: 1, an: 3)
            let questionOffset = wire.count
            wire += question(name(["a", "example", "com"]), type: .aaaa)
            wire += record(pointer(questionOffset + 2), type: .dname, ttl: 300, rdata: name(["example", "net"]))
            let targetOffset = wire.count + 2 + recordFixedLength
            wire += record(pointer(questionOffset), type: .cname, ttl: 300, rdata: name(["a", "example", "net"]))
            wire += record(pointer(targetOffset), type: .aaaa, ttl: 60, rdata: ipv6Address)
            return wire
        }()
        
        /// www.example.com AAAA with its signature, as a DO query gets it: the RRSIG RDATA is opaque filler.
        static let rrsigResponse: [UInt8] = {
            var wire = header(flags: 0x81A0, qd: 1, an: 2)
            wire += question(name(["www", "example", "com"]), type: .aaaa)
            wire += record(pointer(12), type: .aaaa, ttl: 60, rdata: ipv6Address)
            wire += record(pointer(12), type: .rrsig, ttl: 60, rdata: be16(DNSRecordType.aaaa.rawValue) + [UInt8](repeating: 0xAB, count: 24))
            return wire
        }()
        
        static let ptrResponse: [UInt8] = {
            var wire = header(flags: 0x8180, qd: 1, an: 1)
            let questionOffset = wire.count
            wire += question(name(["4", "3", "2", "1", "in-addr", "arpa"]), type: .ptr)
            wire += record(pointer(questionOffset), type: .ptr, ttl: 3600, rdata: name(["host", "example", "com"]))
            return wire
        }()
        
        /// The SOA RDATA is opaque, so the pointers in it stay raw bytes.
        static let soaRData: [UInt8] = pointer(12) + pointer(12) + [UInt8](0..<20)
        
        static let nxdomainResponse: [UInt8] = {
            var wire = header(flags: 0x8183, qd: 1, ns: 1)
            let questionOffset = wire.count
            wire += question(name(["missing", "example", "com"]), type: .a)
            wire += record(pointer(questionOffset + 8), type: .soa, ttl: 900, rdata: soaRData)
            return wire
        }()
        
        /// QR, TC, RD and RA set, with the question and no answers.
        static let truncatedResponse: [UInt8] = header(flags: 0x8380, qd: 1) + question(name(["example", "com"]), type: .a)
        
        static let udpPayloadSize: UInt16 = 1232
        static let optOptions: [UInt8] = [0x00, 0x0A, 0x00, 0x02, 0xAB, 0xCD]
        
        /// RD and AD set, plus an OPT record: UDP size 1232, the DO bit, one option.
        static let ednsQuery: [UInt8] = {
            var wire = header(flags: 0x0120, qd: 1, ar: 1)
            wire += question(name(["example", "com"]), type: .a)
            wire += record([0], type: .opt, recordClass: DNSRecordClass(rawValue: udpPayloadSize), ttl: 0x00008000, rdata: optOptions)
            return wire
        }()
        
        static let txtRData: [UInt8] = [5] + Array("hello".utf8)
        /// Preference 10, then a name that ends in a pointer: opaque, so not decompressed.
        static let mxRData: [UInt8] = be16(10) + name(["mail"], endingWith: pointer(12))
        
        static let txtMXResponse: [UInt8] = {
            var wire = header(flags: 0x8180, qd: 1, an: 2)
            wire += question(name(["example", "com"]), type: .mx)
            wire += record(pointer(12), type: .mx, ttl: 3600, rdata: mxRData)
            wire += record(pointer(12), type: .txt, ttl: 60, rdata: txtRData)
            return wire
        }()
        
        /// Every valid sample, for the fuzz corpus.
        static let corpus: [[UInt8]] = [
            aQuery,
            rootNSQuery,
            cnameChainResponse,
            dnameResponse,
            rrsigResponse,
            nsResponse,
            ptrResponse,
            nxdomainResponse,
            truncatedResponse,
            ednsQuery,
            txtMXResponse,
            pointerChainMessage(hops: 6)
        ]
    }
}
