//
//  DNSMessage.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// A record type (RFC 1035 §3.2.2). Unknown values are kept, not refused.
public struct DNSRecordType: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt16
    
    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }
    
    public static let a = DNSRecordType(rawValue: 1)
    public static let ns = DNSRecordType(rawValue: 2)
    public static let cname = DNSRecordType(rawValue: 5)
    public static let soa = DNSRecordType(rawValue: 6)
    public static let ptr = DNSRecordType(rawValue: 12)
    public static let mx = DNSRecordType(rawValue: 15)
    public static let txt = DNSRecordType(rawValue: 16)
    public static let aaaa = DNSRecordType(rawValue: 28)
    public static let srv = DNSRecordType(rawValue: 33)
    public static let dname = DNSRecordType(rawValue: 39)
    public static let opt = DNSRecordType(rawValue: 41)
    public static let rrsig = DNSRecordType(rawValue: 46)
    public static let https = DNSRecordType(rawValue: 65)
    public static let any = DNSRecordType(rawValue: 255)
}

/// A record class. On an OPT record the field carries the sender's UDP payload
/// size (RFC 6891), so the raw value stays available.
public struct DNSRecordClass: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt16
    
    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }
    
    public static let internet = DNSRecordClass(rawValue: 1)
    public static let any = DNSRecordClass(rawValue: 255)
}

public extension DNSHeader {
    /// OPCODE 0, a standard query (RFC 1035 §4.1.1). Policy has rules for no other kind.
    static let standardQueryOpcode: UInt8 = 0
    /// RCODE 0, "No Error".
    static let noErrorCode: UInt8 = 0
    /// RCODE 2, "Server Failure".
    static let serverFailureCode: UInt8 = 2
    /// RCODE 3, "Non-Existent Domain".
    static let nameErrorCode: UInt8 = 3
}

/// The fixed header with its flag word decoded. The reserved Z bit is ignored,
/// as RFC 1035 asks of a receiver.
public struct DNSHeader: Sendable, Equatable {
    public var id: UInt16
    public var isResponse: Bool
    public var opcode: UInt8
    public var isAuthoritative: Bool
    public var isTruncated: Bool
    public var recursionDesired: Bool
    public var recursionAvailable: Bool
    public var isAuthenticData: Bool
    public var checkingDisabled: Bool
    /// The 4-bit response code; an EDNS extension is not merged in.
    public var responseCode: UInt8
    
    public init(
        id: UInt16,
        isResponse: Bool,
        opcode: UInt8,
        isAuthoritative: Bool,
        isTruncated: Bool,
        recursionDesired: Bool,
        recursionAvailable: Bool,
        isAuthenticData: Bool,
        checkingDisabled: Bool,
        responseCode: UInt8
    ) {
        self.id = id
        self.isResponse = isResponse
        self.opcode = opcode
        self.isAuthoritative = isAuthoritative
        self.isTruncated = isTruncated
        self.recursionDesired = recursionDesired
        self.recursionAvailable = recursionAvailable
        self.isAuthenticData = isAuthenticData
        self.checkingDisabled = checkingDisabled
        self.responseCode = responseCode
    }
}

/// One question entry.
public struct DNSQuestion: Sendable, Equatable {
    public var name: DNSName
    public var type: DNSRecordType
    public var recordClass: DNSRecordClass
    
    public init(name: DNSName, type: DNSRecordType, recordClass: DNSRecordClass) {
        self.name = name
        self.type = type
        self.recordClass = recordClass
    }
}

/// The RDATA of a record. Only the types a filter acts on are decoded; every
/// other type stays opaque and is never interpreted.
public enum DNSRecordData: Sendable, Equatable {
    /// An IPv4 address, decoded big-endian from exactly 4 bytes.
    case a(UInt32)
    /// An IPv6 address, decoded big-endian from exactly 16 bytes.
    case aaaa(UInt128)
    case cname(DNSName)
    case ns(DNSName)
    case ptr(DNSName)
    /// The RDATA of any other type, as received and bounded by RDLENGTH. Types
    /// with embedded names (SOA, MX, SRV, ...) can hold compression pointers
    /// relative to the original message, so the bytes are not self-contained
    /// and must not be re-emitted into another message.
    case opaque([UInt8])
}

/// One resource record, with the TTL left as the sender wrote it.
public struct DNSResourceRecord: Sendable, Equatable {
    public var name: DNSName
    public var type: DNSRecordType
    public var recordClass: DNSRecordClass
    public var ttl: UInt32
    public var data: DNSRecordData
    
    public init(name: DNSName, type: DNSRecordType, recordClass: DNSRecordClass, ttl: UInt32, data: DNSRecordData) {
        self.name = name
        self.type = type
        self.recordClass = recordClass
        self.ttl = ttl
        self.data = data
    }
}

/// A DNS message decoded from the wire (RFC 1035, with EDNS OPT per RFC 6891).
///
/// Trust boundary TB10: the bytes are hostile. Every length and count is checked against the
/// input before allocation. Compression pointers must point strictly backward, and trailing
/// bytes are refused. Any input yields a message or one ``DNSParseError`` with no content.
public struct DNSMessage: Sendable, Equatable {
    public let header: DNSHeader
    /// The question, or nil when QDCOUNT is 0.
    public let question: DNSQuestion?
    public let answers: [DNSResourceRecord]
    public let authorities: [DNSResourceRecord]
    public let additionals: [DNSResourceRecord]
    
    /// The wire offset of the TTL field of every record except the OPT pseudo-record, in
    /// message order. A cache rewrites the TTLs in place at these offsets, because it
    /// cannot re-serialize a record whose opaque RDATA may hold compression pointers.
    /// At most ``DNSLimits/maximumRecordCount`` entries, each inside the parsed bytes.
    let ttlOffsets: [Int]
    
    /// The EDNS OPT pseudo-record, which only the additional section can hold.
    public var opt: DNSResourceRecord? {
        additionals.first { $0.type == .opt }
    }
    
    public init(wire bytes: [UInt8]) throws(DNSParseError) {
        guard !bytes.isEmpty else {
            throw .empty
        }
        guard bytes.count <= DNSLimits.maximumMessageLength else {
            throw .oversizeMessage
        }
        guard bytes.count >= DNSLimits.headerLength else {
            throw .truncated
        }
        
        var reader = DNSWireReader(bytes)
        let id = try reader.readUInt16()
        let flags = try reader.readUInt16()
        let questionCount = try Int(reader.readUInt16())
        let answerCount = try Int(reader.readUInt16())
        let authorityCount = try Int(reader.readUInt16())
        let additionalCount = try Int(reader.readUInt16())
        
        guard questionCount <= DNSLimits.maximumQuestionCount else {
            throw .tooManyQuestions
        }
        let recordCount = answerCount + authorityCount + additionalCount
        guard recordCount <= DNSLimits.maximumRecordCount else {
            throw .tooManyRecords
        }
        // Counts are a claim by the sender. Prove the bytes exist before reserving for them.
        let minimumLength = questionCount * DNSLimits.minimumQuestionLength + recordCount * DNSLimits.minimumRecordLength
        guard minimumLength <= reader.remaining else {
            throw .countExceedsLength
        }
        
        var question: DNSQuestion?
        if questionCount == 1 {
            let name = try DNSName.read(from: &reader)
            let type = try DNSRecordType(rawValue: reader.readUInt16())
            // OPT is a pseudo-record of the additional section; as a query type it is malformed.
            guard type != .opt else {
                throw .misplacedOPT
            }
            let recordClass = try DNSRecordClass(rawValue: reader.readUInt16())
            question = DNSQuestion(name: name, type: type, recordClass: recordClass)
        }
        
        var sawOPT = false
        var ttlOffsets: [Int] = []
        ttlOffsets.reserveCapacity(recordCount)
        let answers = try Self.readRecords(count: answerCount, section: .answer, reader: &reader, sawOPT: &sawOPT, ttlOffsets: &ttlOffsets)
        let authorities = try Self.readRecords(count: authorityCount, section: .authority, reader: &reader, sawOPT: &sawOPT, ttlOffsets: &ttlOffsets)
        let additionals = try Self.readRecords(count: additionalCount, section: .additional, reader: &reader, sawOPT: &sawOPT, ttlOffsets: &ttlOffsets)
        
        guard reader.remaining == 0 else {
            throw .trailingBytes
        }
        
        header = DNSHeader(
            id: id,
            isResponse: flags & DNSWireBits.response != 0,
            opcode: UInt8((flags >> 11) & 0x000F),
            isAuthoritative: flags & DNSWireBits.authoritative != 0,
            isTruncated: flags & DNSWireBits.truncated != 0,
            recursionDesired: flags & DNSWireBits.recursionDesired != 0,
            recursionAvailable: flags & DNSWireBits.recursionAvailable != 0,
            isAuthenticData: flags & DNSWireBits.authenticData != 0,
            checkingDisabled: flags & DNSWireBits.checkingDisabled != 0,
            responseCode: UInt8(flags & 0x000F)
        )
        self.question = question
        self.answers = answers
        self.authorities = authorities
        self.additionals = additionals
        self.ttlOffsets = ttlOffsets
    }
    
    private init(header: DNSHeader, question: DNSQuestion?, answers: [DNSResourceRecord], authorities: [DNSResourceRecord], additionals: [DNSResourceRecord], ttlOffsets: [Int]) {
        self.header = header
        self.question = question
        self.answers = answers
        self.authorities = authorities
        self.additionals = additionals
        self.ttlOffsets = ttlOffsets
    }
    
    /// The same message with every non-OPT TTL lowered to at most `limit`. The offsets stay
    /// valid because only the values change.
    func cappingTTLs(at limit: UInt32) -> DNSMessage {
        func capped(_ records: [DNSResourceRecord]) -> [DNSResourceRecord] {
            records.map { record in
                var record = record
                if record.type != .opt {
                    record.ttl = min(record.ttl, limit)
                }
                return record
            }
        }
        return DNSMessage(header: header, question: question, answers: capped(answers), authorities: capped(authorities), additionals: capped(additionals), ttlOffsets: ttlOffsets)
    }
    
    /// Equality of the decoded content. The offsets describe one encoding, not the
    /// message, so two encodings of the same message stay equal.
    public static func == (lhs: DNSMessage, rhs: DNSMessage) -> Bool {
        lhs.header == rhs.header
            && lhs.question == rhs.question
            && lhs.answers == rhs.answers
            && lhs.authorities == rhs.authorities
            && lhs.additionals == rhs.additionals
    }
}

private extension DNSMessage {
    enum Section {
        case answer
        case authority
        case additional
    }
    
    static func readRecords(
        count: Int,
        section: Section,
        reader: inout DNSWireReader,
        sawOPT: inout Bool,
        ttlOffsets: inout [Int]
    ) throws(DNSParseError) -> [DNSResourceRecord] {
        var records: [DNSResourceRecord] = []
        records.reserveCapacity(count)
        for _ in 0..<count {
            let name = try DNSName.read(from: &reader)
            let type = try DNSRecordType(rawValue: reader.readUInt16())
            let recordClass = try DNSRecordClass(rawValue: reader.readUInt16())
            let ttlOffset = reader.offset
            let ttl = try reader.readUInt32()
            let length = try Int(reader.readUInt16())
            guard length <= reader.remaining else {
                throw .truncated
            }
            
            if type == .opt {
                guard section == .additional, name.isRoot else {
                    throw .misplacedOPT
                }
                guard !sawOPT else {
                    throw .duplicateOPT
                }
                sawOPT = true
            }
            
            let data = try readData(type: type, length: length, reader: &reader)
            if type != .opt {
                ttlOffsets.append(ttlOffset)
            }
            records.append(DNSResourceRecord(name: name, type: type, recordClass: recordClass, ttl: ttl, data: data))
        }
        return records
    }
    
    static func readData(type: DNSRecordType, length: Int, reader: inout DNSWireReader) throws(DNSParseError) -> DNSRecordData {
        switch type {
        case .a:
            guard length == 4 else {
                throw .invalidRDataLength
            }
            return try .a(reader.readUInt32())
        case .aaaa:
            guard length == 16 else {
                throw .invalidRDataLength
            }
            return try .aaaa(reader.readUInt128())
        case .cname, .ns, .ptr:
            // A name in RDATA may point back into the message, but it must end exactly
            // where RDLENGTH says, or a parser and a downstream reader would disagree on the record.
            let end = reader.offset + length
            let name = try DNSName.read(from: &reader)
            guard reader.offset == end else {
                throw .invalidRDataLength
            }
            switch type {
            case .cname: return .cname(name)
            case .ns: return .ns(name)
            default: return .ptr(name)
            }
        default:
            return try .opaque(reader.readBytes(count: length))
        }
    }
}
