//
//  DNSParserFuzzTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
import WardAxisCoreSynthetic
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder

/// Seeded mutation of valid messages, then random buffers, through the single
/// fuzz entry (ADR 0031 D6). A trap kills the run; the checks here catch a
/// wrong result. To reproduce a failure, rerun with the seed and read the
/// iteration number in the issue text.
@Suite("DNS parser fuzz")
struct DNSParserFuzzTests {
    static let seed: UInt64 = 0x5EED0031
    static let mutationIterations = 50_000
    static let randomBufferCount = 2000
    
    /// The display name repeats the constants above: keep them in step.
    @Test
    func `Mutation of valid messages: 50,000 iterations, seed 0x5EED0031`() {
        var mutator = Mutator(rng: SeededGenerator(seed: Self.seed), corpus: Wire.Sample.corpus)
        var violations: [String] = []
        var successes = 0
        var failureKinds: [String: Int] = [:]
        
        for iteration in 0..<Self.mutationIterations {
            let bytes = mutator.next()
            switch DNSFuzzEntry.parse(bytes) {
            case .success(let message):
                successes += 1
                if let problem = invariantViolation(message) {
                    violations.append("iteration \(iteration): \(problem) in \(hex(bytes))")
                }
                if DNSFuzzEntry.parse(bytes) != .success(message) {
                    violations.append("iteration \(iteration): replay differs for \(hex(bytes))")
                }
            case .failure(let error):
                failureKinds[String(describing: error), default: 0] += 1
            }
            if bytes.withUnsafeBytes({ DNSFuzzEntry.parse($0) }) != DNSFuzzEntry.parse(bytes) {
                violations.append("iteration \(iteration): buffer entry differs for \(hex(bytes))")
            }
        }
        
        #expect(violations.isEmpty, "seed \(Self.seed): \(violations.prefix(3))")
        // The pass must reach both outcomes and several error paths, or it fuzzes nothing.
        #expect(successes > 1000)
        #expect(failureKinds.count >= 8, "kinds reached: \(failureKinds.keys.sorted())")
    }
    
    @Test
    func `Random buffers: 2,000 buffers up to 65,535 bytes, seed 0x5EED0031`() {
        var rng = SeededGenerator(seed: Self.seed ^ 0xA5A5A5A5)
        var violations: [String] = []
        
        for index in 0..<Self.randomBufferCount {
            // Half the buffers are short, so the parser meets them in the 12-byte neighbourhood too.
            let length = index.isMultiple(of: 2) ? rng.next(below: 512) : rng.next(below: DNSLimits.maximumMessageLength + 1)
            var bytes = randomBytes(count: length, using: &rng)
            // A uniform header declares counts far past the bytes, so most buffers stop at the count check.
            // Every third buffer gets small counts, to push the parser into names and records.
            if index.isMultiple(of: 3), bytes.count >= DNSLimits.headerLength {
                for field in 0..<4 {
                    bytes[4 + 2 * field] = 0
                    bytes[5 + 2 * field] = UInt8(rng.next(below: field == 0 ? 2 : 4))
                }
            }
            if case .success(let message) = DNSFuzzEntry.parse(bytes), let problem = invariantViolation(message) {
                violations.append("buffer \(index): \(problem)")
            }
            if bytes.withUnsafeBytes({ DNSFuzzEntry.parse($0) }) != DNSFuzzEntry.parse(bytes) {
                violations.append("buffer \(index): buffer entry differs")
            }
        }
        
        #expect(violations.isEmpty, "seed \(Self.seed): \(violations.prefix(3))")
    }
    
    @Test(arguments: [65_536, 65_537, 100_000, 1_000_000])
    func `Oversize buffers are refused through both entry points`(count: Int) {
        let bytes = [UInt8](repeating: 0xC0, count: count)
        
        #expect(DNSFuzzEntry.parse(bytes) == .failure(.oversizeMessage))
        #expect(bytes.withUnsafeBytes { DNSFuzzEntry.parse($0) } == .failure(.oversizeMessage))
    }
    
    @Test
    func `The mutation stream is a pure function of the seed`() {
        var first = Mutator(rng: SeededGenerator(seed: Self.seed), corpus: Wire.Sample.corpus)
        var second = Mutator(rng: SeededGenerator(seed: Self.seed), corpus: Wire.Sample.corpus)
        
        for _ in 0..<200 {
            #expect(first.next() == second.next())
        }
    }
}

// MARK: - Mutation

private struct Mutator {
    var rng: SeededGenerator
    let corpus: [[UInt8]]
    
    /// A corpus item with 0 to 3 mutations. Zero keeps the valid message in the stream.
    mutating func next() -> [UInt8] {
        var bytes = corpus[rng.next(below: corpus.count)]
        for _ in 0..<rng.next(below: 4) {
            mutate(&bytes)
        }
        return bytes
    }
    
    private mutating func mutate(_ bytes: inout [UInt8]) {
        switch rng.next(below: 9) {
        case 0: flipBit(&bytes)
        case 1: overwriteByte(&bytes)
        case 2: truncate(&bytes)
        case 3: insert(&bytes)
        case 4: splice(&bytes)
        case 5: overwriteCount(&bytes)
        case 6: deleteRange(&bytes)
        case 7: plantInterestingByte(&bytes)
        default: plantPointer(&bytes)
        }
    }
    
    private mutating func flipBit(_ bytes: inout [UInt8]) {
        guard !bytes.isEmpty else { return }
        bytes[rng.next(below: bytes.count)] ^= 1 << UInt8(rng.next(below: 8))
    }
    
    private mutating func overwriteByte(_ bytes: inout [UInt8]) {
        guard !bytes.isEmpty else { return }
        bytes[rng.next(below: bytes.count)] = UInt8(truncatingIfNeeded: rng.next())
    }
    
    private mutating func truncate(_ bytes: inout [UInt8]) {
        bytes.removeSubrange(rng.next(below: bytes.count + 1)...)
    }
    
    private mutating func insert(_ bytes: inout [UInt8]) {
        let position = rng.next(below: bytes.count + 1)
        let extra = (0..<(1 + rng.next(below: 16))).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
        bytes.insert(contentsOf: extra, at: position)
    }
    
    private mutating func splice(_ bytes: inout [UInt8]) {
        let other = corpus[rng.next(below: corpus.count)]
        let head = bytes[..<rng.next(below: bytes.count + 1)]
        let tail = other[rng.next(below: other.count + 1)...]
        bytes = Array(head) + Array(tail)
    }
    
    /// Sets one of the four section counts. Half the values are huge, half are small enough to pass the count check.
    private mutating func overwriteCount(_ bytes: inout [UInt8]) {
        guard bytes.count >= DNSLimits.headerLength else { return }
        let offset = 4 + 2 * rng.next(below: 4)
        let value = rng.nextBool() ? UInt16(truncatingIfNeeded: rng.next()) : UInt16(rng.next(below: 4))
        bytes[offset] = UInt8(value >> 8)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }
    
    private mutating func deleteRange(_ bytes: inout [UInt8]) {
        guard !bytes.isEmpty else { return }
        let start = rng.next(below: bytes.count)
        let end = min(bytes.count, start + 1 + rng.next(below: 8))
        bytes.removeSubrange(start..<end)
    }
    
    /// Length octets and pointer prefixes are the bytes that steer the name decoder.
    private mutating func plantInterestingByte(_ bytes: inout [UInt8]) {
        guard !bytes.isEmpty else { return }
        let values: [UInt8] = [0x00, 0x01, 0x3F, 0x40, 0x80, 0xBF, 0xC0, 0xFF]
        bytes[rng.next(below: bytes.count)] = values[rng.next(below: values.count)]
    }
    
    private mutating func plantPointer(_ bytes: inout [UInt8]) {
        guard bytes.count >= 2 else { return }
        let position = rng.next(below: bytes.count - 1)
        let target = rng.next(below: bytes.count)
        bytes[position] = 0xC0 | UInt8(target >> 8)
        bytes[position + 1] = UInt8(target & 0xFF)
    }
}

private func randomBytes(count: Int, using rng: inout SeededGenerator) -> [UInt8] {
    let words = (0..<(count + 7) / 8).map { _ in rng.next() }
    return words.withUnsafeBytes { Array($0.prefix(count)) }
}

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String($0, radix: 16) }.joined(separator: " ")
}

// MARK: - Invariants

/// What every parsed message promises, whatever the input was (ADR 0031 D1, D3).
private func invariantViolation(_ message: DNSMessage) -> String? {
    if message.question?.type == .opt {
        return "OPT as the question type"
    }
    let records = message.answers + message.authorities + message.additionals
    if records.count > DNSLimits.maximumRecordCount {
        return "more than \(DNSLimits.maximumRecordCount) records"
    }
    let names = (message.question.map { [$0.name] } ?? []) + records.map(\.name) + records.compactMap { record -> DNSName? in
        switch record.data {
        case .cname(let name), .ns(let name), .ptr(let name): name
        default: nil
        }
    }
    for name in names {
        guard name.labels.allSatisfy({ (1...DNSLimits.maximumLabelLength).contains($0.count) }) else {
            return "a label outside 1...63 bytes"
        }
        guard name.labels.reduce(1, { $0 + 1 + $1.count }) <= DNSLimits.maximumNameLength else {
            return "a name above 255 wire bytes"
        }
    }
    if (message.answers + message.authorities).contains(where: { $0.type == .opt }) {
        return "OPT outside the additional section"
    }
    if records.filter({ $0.type == .opt }).count > 1 {
        return "more than one OPT"
    }
    for record in records {
        switch (record.type, record.data) {
        case (.a, .a), (.aaaa, .aaaa): continue
        case (.cname, .cname), (.ns, .ns), (.ptr, .ptr): continue
        case (let type, .opaque) where ![.a, .aaaa, .cname, .ns, .ptr].contains(type): continue
        default: return "RDATA does not match type \(record.type.rawValue)"
        }
    }
    return nil
}
