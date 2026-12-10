//
//  URLFilterPrefilterTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCoreSynthetic
@testable import WardAxisPolicy

private func bytes(_ text: String) -> [UInt8] {
    Array(text.utf8)
}

/// The vectors of Apple's `FNVHashTests`, `MurmurHashTests` and `SwiftBloomFilterTests` (sample
/// "Filtering traffic by URL"), so the bytes this code writes are the bytes the system probes.
@Suite("URL filter prefilter hashes")
struct URLFilterHashTests {
    @Test(arguments: [
        ("", 0x811C9DC5), ("a", 0xE40C292C),
        ("test", 0xAFD071E5),
        ("foobar", 0xBF9CF968),
        ("Hello, world!", 0xED90F094),
        ("The quick brown fox jumps over the lazy dog", 0x048FFF90)
    ] as [(String, UInt32)])
    func `FNV-1a 32 matches the published vectors`(_ input: String, _ expected: UInt32) {
        #expect(URLFilterHash.fnv1a32(bytes(input)) == expected)
    }
    
    @Test
    func `FNV-1a 32 of the Hello bytes with non-ASCII tail`() {
        #expect(URLFilterHash.fnv1a32(bytes("Hello!") + [0x01, 0xFF, 0xED]) == 0xFD9D3881)
    }
    
    @Test(arguments: [
        ("", UInt64(0xCBF29CE484222325)),
        ("a", 0xAF63DC4C8601EC8C),
        ("foobar", 0x85944171F73967E8)
    ])
    func `FNV-1a 64 matches the published vectors`(_ input: String, _ expected: UInt64) {
        #expect(URLFilterHash.fnv1a64(bytes(input)) == expected)
    }
    
    @Test(arguments: [
        ("", 0x00000000, 0x00000000),
        ("", 0x00000001, 0x514E28B7),
        ("", 0xFFFFFFFF, 0x81F16F39),
        ("test", 0x00000000, 0xBA6BD213),
        ("test", 0x9747B28C, 0x704B81DC),
        ("foobar", 0x00000000, 0xA4C4D4BD),
        ("Hello, world!", 0x00000000, 0xC0363E43),
        ("Hello, world!", 0x9747B28C, 0x24884CBA),
        ("The quick brown fox jumps over the lazy dog", 0x00000000, 0x2E4FF723),
        ("The quick brown fox jumps over the lazy dog", 0x9747B28C, 0x2FA826CD)
    ] as [(String, UInt32, UInt32)])
    func `MurmurHash3 x86_32 matches the published vectors`(_ input: String, _ seed: UInt32, _ expected: UInt32) {
        #expect(URLFilterHash.murmur3x86_32(bytes(input), seed: seed) == expected)
    }
}

@Suite("URL filter prefilter")
struct URLFilterPrefilterTests {
    private static let appleItems = [
        "example.com",
        "example2.com",
        "example3.com",
        "example4.com",
        "example5.com",
        "example6.com",
        "example7.com",
        "example8.com",
        "example9.com",
        "example10.com/resource?query=bugs"
    ]
    
    private static func filter(_ count: Int) throws -> URLFilterPrefilter {
        try #require(URLFilterPrefilter(keywords: (0..<count).map { "host\($0).example" }))
    }
    
    // MARK: - Byte compatibility with Apple's SwiftBloomFilter
    
    @Test
    func `The bits equal Apple's published filter for the same items and seed`() throws {
        let filter = try #require(URLFilterPrefilter(keywords: Self.appleItems, seed: 1_267_652_889))
        
        #expect(filter.bitCount == 144)
        #expect(filter.hashCount == 10)
        #expect(filter.murmurSeed == 1_267_652_889)
        #expect(try filter.bits == [UInt8](#require(Data(base64Encoded: "JGguOvZzlBEHYkUWJC5vw/eH"))))
    }
    
    @Test
    func `Bits are least significant first, so byte 0 of Apple's filter is bits 2 and 5`() throws {
        let filter = try #require(URLFilterPrefilter(keywords: Self.appleItems, seed: 1_267_652_889))
        
        #expect(filter.bits[0] == 0x24)
        #expect(filter.bits[0] & 0b00000100 != 0)
        #expect(filter.bits[0] & 0b00100000 != 0)
        #expect(filter.bits[0] & 0b00000001 == 0)
    }
    
    @Test(arguments: [
        (1, 15, 11), (2, 29, 11), (3, 44, 11), (10, 144, 10), (100, 1438, 10), (1000, 14_378, 10), (16_384, 235_563, 10)
    ])
    func `The size follows Apple's formulas`(_ count: Int, _ bitCount: Int, _ hashCount: Int) {
        let sizing = URLFilterPrefilter.sizing(itemCount: count)
        
        #expect(sizing.bitCount == bitCount)
        #expect(sizing.hashCount == hashCount)
    }
    
    // MARK: - Shape
    
    @Test
    func `Every keyword is a member`() throws {
        let keywords = (0..<500).map { "host\($0).example" }
        let filter = try #require(URLFilterPrefilter(keywords: keywords))
        
        for keyword in keywords {
            #expect(filter.contains(keyword))
        }
    }
    
    @Test
    func `The byte count is the bit count rounded up to a byte`() throws {
        for count in [1, 2, 7, 10, 333] {
            let filter = try Self.filter(count)
            
            #expect(filter.bits.count == (filter.bitCount + 7) / 8)
        }
    }
    
    @Test
    func `No keyword gives one zero byte that nothing matches`() throws {
        let filter = try #require(URLFilterPrefilter(keywords: []))
        
        #expect(filter.bitCount == 8)
        #expect(filter.hashCount == 1)
        #expect(filter.bits == [0])
        #expect(filter.tag == "v1-af63bd4c8601b7df-8")
        for probe in ["", "example.com", "a", "blocked.wardaxis.test"] {
            #expect(!filter.contains(probe))
        }
    }
    
    // MARK: - Determinism
    
    @Test
    func `The same keywords give the same seed, bits and tag, whatever their order or repeats`() throws {
        let keywords = ["b.example", "a.example", "c.example"]
        let first = try #require(URLFilterPrefilter(keywords: keywords))
        let reordered = try #require(URLFilterPrefilter(keywords: ["c.example", "b.example", "a.example", "b.example"]))
        
        #expect(first == reordered)
        #expect(first.murmurSeed == URLFilterHash.fnv1a32(bytes("a.example\nb.example\nc.example")))
    }
    
    @Test
    func `A changed keyword set changes the tag`() throws {
        let first = try #require(URLFilterPrefilter(keywords: ["a.example"]))
        let second = try #require(URLFilterPrefilter(keywords: ["a.example", "b.example"]))
        let third = try #require(URLFilterPrefilter(keywords: ["a.example", "c.example"]))
        
        #expect(Set([first.tag, second.tag, third.tag]).count == 3)
    }
    
    @Test
    func `The tag is the version, the bit hash in 16 hex digits and the bit count`() throws {
        let filter = try Self.filter(10)
        
        let expectedHash = String(URLFilterHash.fnv1a64(filter.bits), radix: 16)
        #expect(filter.tag == "v1-" + String(repeating: "0", count: 16 - expectedHash.count) + expectedHash + "-\(filter.bitCount)")
        #expect(filter.tag.hasPrefix("v1-"))
        #expect(filter.tag.split(separator: "-").map(\.count) == [2, 16, String(filter.bitCount).count])
    }
    
    // MARK: - Bounds
    
    @Test
    func `The most keywords one policy can hold fit in at most 29 KiB`() throws {
        let filter = try Self.filter(URLFilterPrefilter.maximumKeywordCount)
        
        #expect(URLFilterPrefilter.maximumKeywordCount == 16_384)
        #expect(filter.bitCount == 235_563)
        #expect(filter.bits.count == 29_446)
        #expect(filter.bits.count <= 29 * 1024)
    }
    
    @Test
    func `One keyword more than the bound is refused`() {
        let keywords = (0...URLFilterPrefilter.maximumKeywordCount).map { "host\($0).example" }
        
        #expect(URLFilterPrefilter(keywords: keywords) == nil)
    }
    
    @Test
    func `Repeats do not count against the bound`() {
        let keywords = (0..<(URLFilterPrefilter.maximumKeywordCount * 2)).map { "host\($0 % 10).example" }
        
        #expect(URLFilterPrefilter(keywords: keywords) != nil)
    }
    
    @Test
    func `An empty keyword or one longer than a host name is refused`() {
        #expect(URLFilterPrefilter(keywords: ["a.example", ""]) == nil)
        #expect(URLFilterPrefilter(keywords: [String(repeating: "a", count: 254)]) == nil)
        #expect(URLFilterPrefilter(keywords: [String(repeating: "a", count: 253)]) != nil)
    }
    
    // MARK: - False positives
    
    @Test
    func `A seeded set of non-members is matched at about the design rate`() throws {
        var random = SeededGenerator(seed: 0x5EED0038)
        let members = (0..<1000).map { _ in "m\(random.next()).example.test" }
        let filter = try #require(URLFilterPrefilter(keywords: members))
        let probes = 20_000
        
        var falsePositives = 0
        for _ in 0..<probes where filter.contains("n\(random.next()).other.test") {
            falsePositives += 1
        }
        
        // Design rate 0.1 percent: 20 expected. The bound leaves room for variance, not for a broken hash.
        #expect(falsePositives <= 60)
    }
}
