//
//  URLFilterPrefilter.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The Bloom filter the system URL filter checks before it asks the PIR server (ADR 0038 D2).
///
/// Trust boundary: TB15. The bytes must equal what Apple's `SwiftBloomFilter` builds from the same
/// keywords and seed, because the system probes the bits with its own copy of that algorithm. A
/// difference is a lost deny. The seed is derived from the keywords, so one policy always gives
/// the same bytes and a changed policy changes the tag.
public struct URLFilterPrefilter: Sendable, Equatable {
    /// Every host of every rule that ``PolicyLimits`` allows in one policy.
    public static let maximumKeywordCount = PolicyLimits.maximumRuleCount * PolicyLimits.maximumHostsPerRule
    
    /// Bloom bits, least significant bit first within each byte.
    public let bits: [UInt8]
    public let bitCount: Int
    public let hashCount: Int
    public let murmurSeed: UInt32
    
    /// A change detector for the system's `existingPrefilterTag`, not a security control.
    public let tag: String
    
    /// `nil` when `keywords` is over ``maximumKeywordCount`` after duplicates are removed, or holds a
    /// keyword that is empty or longer than a host name can be, so the work stays bounded.
    public init?(keywords: [String]) {
        self.init(keywords: keywords, seed: nil)
    }
    
    /// The prefilter of every host `policy` blocks, through the one compiler the server database tool
    /// shares, so the extension and the PIR database agree. `nil` under the same bounds as
    /// ``init(keywords:)``.
    public init?(policy: SecurityPolicy) {
        self.init(keywords: URLFilterKeywords.compile(policy).keywords)
    }
    
    /// A fixed `seed` is for tests that compare the bytes with Apple's published ones.
    init?(keywords: [String], seed: UInt32?) {
        let unique = Set(keywords).sorted()
        guard unique.count <= Self.maximumKeywordCount,
              unique.allSatisfy({ (1...Self.maximumKeywordLength).contains($0.utf8.count) })
        else {
            return nil
        }
        murmurSeed = seed ?? URLFilterHash.fnv1a32(Array(unique.joined(separator: "\n").utf8))
        let sizing = Self.sizing(itemCount: unique.count)
        bitCount = sizing.bitCount
        hashCount = sizing.hashCount
        var bits = [UInt8](repeating: 0, count: (sizing.bitCount + 7) / 8)
        for keyword in unique {
            for index in Self.indexes(of: Array(keyword.utf8), bitCount: sizing.bitCount, hashCount: sizing.hashCount, seed: murmurSeed) {
                bits[index / 8] |= 1 << UInt8(index % 8)
            }
        }
        self.bits = bits
        tag = "v1-" + Self.hexadecimal(URLFilterHash.fnv1a64(bits)) + "-" + String(sizing.bitCount)
    }
    
    /// `true` when every bit of `keyword` is set: a member, or a false positive of about 0.1 percent.
    public func contains(_ keyword: String) -> Bool {
        Self.indexes(of: Array(keyword.utf8), bitCount: bitCount, hashCount: hashCount, seed: murmurSeed).allSatisfy {
            bits[$0 / 8] & (1 << UInt8($0 % 8)) != 0
        }
    }
    
    static let maximumKeywordLength = 253
    static let falsePositiveRate = 0.001
    private static let ln2 = 0.693147180559945309417232121458176568
    
    /// The formulas and the `Double` arithmetic of Apple's sample, so the sizes match. No keyword
    /// gives one zero byte, which nothing matches.
    static func sizing(itemCount: Int) -> (bitCount: Int, hashCount: Int) {
        guard itemCount > 0 else {
            return (8, 1)
        }
        let count = Double(itemCount)
        let bitCount = UInt32(ceil(-(count * log(falsePositiveRate) / pow(ln2, 2.0))))
        let hashCount = UInt32(ceil((Double(bitCount) / count) * ln2))
        return (Int(bitCount), Int(hashCount))
    }
    
    /// Double hashing in `UInt32`, as the system does: `fnv + i * murmur` wraps before the modulo.
    private static func indexes(of keyword: [UInt8], bitCount: Int, hashCount: Int, seed: UInt32) -> [Int] {
        let fnv = URLFilterHash.fnv1a32(keyword)
        let murmur = URLFilterHash.murmur3x86_32(keyword, seed: seed)
        let modulus = UInt32(bitCount)
        return (0..<hashCount).map { Int((fnv &+ UInt32(truncatingIfNeeded: $0) &* murmur) % modulus) }
    }
    
    private static func hexadecimal(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }
}

/// The three hashes of ``URLFilterPrefilter``, over bytes and free of any Apple-only API.
enum URLFilterHash {
    static func fnv1a32(_ bytes: [UInt8]) -> UInt32 {
        var hash: UInt32 = 0x811C9DC5
        for byte in bytes {
            hash = 0x01000193 &* (hash ^ UInt32(byte))
        }
        return hash
    }
    
    static func fnv1a64(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 0xCBF29CE484222325
        for byte in bytes {
            hash = 0x00000100000001B3 &* (hash ^ UInt64(byte))
        }
        return hash
    }
    
    /// MurmurHash3 x86_32. A short tail is folded as the reference does, little endian.
    static func murmur3x86_32(_ bytes: [UInt8], seed: UInt32) -> UInt32 {
        let c1: UInt32 = 0xCC9E2D51
        let c2: UInt32 = 0x1B873593
        var hash = seed
        let blockCount = bytes.count / 4
        for index in 0..<blockCount {
            let offset = index * 4
            var block = UInt32(bytes[offset])
                | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16
                | UInt32(bytes[offset + 3]) << 24
            block = rotatedLeft(block &* c1, by: 15) &* c2
            hash ^= block
            hash = rotatedLeft(hash, by: 13) &* 5 &+ 0xE6546B64
        }
        let tail = blockCount * 4
        var remaining: UInt32 = 0
        switch bytes.count - tail {
        case 3:
            remaining ^= UInt32(bytes[tail + 2]) << 16
            fallthrough
        case 2:
            remaining ^= UInt32(bytes[tail + 1]) << 8
            fallthrough
        case 1:
            remaining ^= UInt32(bytes[tail])
            hash ^= rotatedLeft(remaining &* c1, by: 15) &* c2
        default:
            break
        }
        hash ^= UInt32(truncatingIfNeeded: bytes.count)
        hash ^= hash >> 16
        hash = hash &* 0x85EBCA6B
        hash ^= hash >> 13
        hash = hash &* 0xC2B2AE35
        hash ^= hash >> 16
        return hash
    }
    
    private static func rotatedLeft(_ value: UInt32, by count: UInt32) -> UInt32 {
        (value << count) | (value >> (32 - count))
    }
}
