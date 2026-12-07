//
//  DNSAnswerCache.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization

/// The bounds of ``DNSAnswerCache``. Fixed numbers, not settings: a cap that a flood can
/// raise is not a cap.
enum DNSCacheLimits {
    /// Entries held at once. With ``maximumEntryLength`` this bounds the cache at 4 MiB.
    static let maximumEntries = 1024
    /// The longest answer stored. A longer one is forwarded and not kept.
    static let maximumEntryLength = 4096
    /// The longest an answer is kept or advertised, in seconds, whatever its TTL says. A
    /// resolver chooses the TTLs, so the cap keeps one answer from outliving a policy change
    /// or a renumbering by more than an hour.
    static let maximumTTL: UInt32 = 3600
    /// The UDP payload size a requester without EDNS can take (RFC 1035 §4.2.1).
    static let classicUDPPayloadSize = 512
}

/// How an answer reaches the requester, which decides the size it may have.
public enum DNSTransport: Sendable, Hashable {
    /// A datagram: an answer longer than the requester's payload size would arrive truncated.
    case datagram
    /// A stream: only the 16-bit length prefix bounds it.
    case stream
}

/// What makes two queries share one answer. Every input the answer depends on is in the key.
/// The AD bit is not: it asks the resolver to report validation (RFC 6840 §5.7). The name is
/// folded to ASCII lowercase (RFC 4343). The resolver is part of the key, so a hostile resolver
/// fills only its own key space.
public struct DNSCacheKey<Resolver: Hashable & Sendable>: Hashable, Sendable {
    let resolver: Resolver
    let name: [UInt8]
    let type: UInt16
    let recordClass: UInt16
    let recursionDesired: Bool
    let checkingDisabled: Bool
    /// The flags and version of the query's OPT record (its TTL field), or `nil` without
    /// EDNS. It carries the DO bit, so a DNSSEC-aware answer is never served to a client
    /// that did not ask for one, and the other way round.
    let optFlags: UInt32?
    
    private static var dnssecOK: UInt32 {
        0x8000
    }
    
    var wantsDNSSEC: Bool {
        optFlags.map { $0 & Self.dnssecOK != 0 } ?? false
    }
}

/// A bounded, TTL-aware store of resolver answers (ADR 0035).
///
/// Trust boundary: TB10. Answers are hostile. The cache keeps raw bytes and rewrites only the
/// ID, the first name and the TTLs, since opaque RDATA can hold compression pointers.
///
/// Stored: only a ``DNSCheckedResponse`` whose RD, CD and DO flags match its key, with RCODE 0,
/// no truncation, an answer, no zero TTL and at most ``DNSCacheLimits/maximumEntryLength``
/// bytes. On a stream, flags tell apart two open queries with one ID and question. Lookup is
/// by question only, so an out-of-bailiwick record cannot answer another name.
///
/// The cache decides no policy, so a rule change needs no flush. Time is `ContinuousClock`,
/// so a wall clock change cannot extend or expire an entry.
public final class DNSAnswerCache<Resolver: Hashable & Sendable>: Sendable {
    public typealias Key = DNSCacheKey<Resolver>
    
    private struct Entry {
        let wire: [UInt8]
        /// The length of the question name's labels, without the root octet.
        let nameLength: Int
        let ttlOffsets: [Int]
        /// Each record's TTL as stored, already capped at ``DNSCacheLimits/maximumTTL``.
        let ttls: [UInt32]
        let stored: ContinuousClock.Instant
        let expiry: ContinuousClock.Instant
        var lastUse: UInt64
    }
    
    private struct State {
        var entries: [Key: Entry] = [:]
        var useCounter: UInt64 = 0
        /// Set by ``removeAll()``: nothing is stored until ``reopen()``.
        var isClosed = false
    }
    
    private let state = Mutex(State())
    
    public init() {}
    
    /// The entries held now, expired ones included until a lookup or an insert removes them.
    var count: Int {
        state.withLock { $0.entries.count }
    }
    
    /// Drops every entry and refuses every store until ``reopen()``. Call it when the provider
    /// stops, so no answer outlives the session, not even one a late exchange delivers after it.
    public func removeAll() {
        state.withLock { state in
            state.entries = [:]
            state.isClosed = true
        }
    }
    
    /// Accepts stores again. The provider calls it at start, before it takes flows.
    public func reopen() {
        state.withLock { $0.isClosed = false }
    }
    
    /// Drops one entry, for a caller that found it defective.
    public func remove(_ key: Key) {
        state.withLock { $0.entries[key] = nil }
    }
    
    // MARK: - Key
    
    /// The key of `query` for `resolver`, or `nil` when the query must bypass the cache.
    public static func key(for query: DNSAdmittedQuery, resolver: Resolver) -> Key? {
        let question = query.identity.question
        switch question.type.rawValue {
        case DNSRecordType.any.rawValue, 251, 252:
            // IXFR, AXFR and ANY: not a lookup of one name and type.
            return nil
        default:
            break
        }
        let message = query.message
        // A query is one question and an optional OPT. Anything else is not a shape the
        // cache has answers for.
        guard message.answers.isEmpty, message.authorities.isEmpty else {
            return nil
        }
        var optFlags: UInt32?
        for record in message.additionals {
            guard record.type == .opt, optFlags == nil,
                  case .opaque(let options) = record.data, options.isEmpty
            else {
                return nil
            }
            optFlags = record.ttl
        }
        return Key(
            resolver: resolver,
            name: question.name.foldedWireLabels,
            type: question.type.rawValue,
            recordClass: question.recordClass.rawValue,
            recursionDesired: message.header.recursionDesired,
            checkingDisabled: message.header.checkingDisabled,
            optFlags: optFlags
        )
    }
    
    /// The largest answer `query`'s sender can take over UDP: 512 bytes, or the payload size
    /// its OPT record states when that is larger (RFC 6891 §6.2.3).
    static func udpLimit(for query: DNSAdmittedQuery) -> Int {
        max(DNSCacheLimits.classicUDPPayloadSize, query.message.opt.map { Int($0.recordClass.rawValue) } ?? 0)
    }
    
    // MARK: - Lookup
    
    /// The cached answer for `key`, patched to answer `query`, or `nil` for a miss.
    ///
    /// Patches the ID, the question name (keeps a DNS 0x20 case echo exact) and each TTL. An
    /// expired entry is removed. An answer over the requester's UDP limit is a miss. The caller
    /// still runs the exchange check on the result.
    public func lookup(_ key: Key, answering query: DNSAdmittedQuery, transport: DNSTransport, now: ContinuousClock.Instant = .now) -> [UInt8]? {
        let name = query.identity.question.name.wireLabels
        let entry = state.withLock { state -> Entry? in
            guard var entry = state.entries[key] else {
                return nil
            }
            guard now < entry.expiry else {
                state.entries[key] = nil
                return nil
            }
            // The key folds names equal, so their lengths are equal. A mismatch is a defect,
            // and the safe answer to a defect is to go upstream.
            guard name.count == entry.nameLength else {
                return nil
            }
            if transport == .datagram, entry.wire.count > Self.udpLimit(for: query) {
                return nil
            }
            state.useCounter &+= 1
            entry.lastUse = state.useCounter
            state.entries[key] = entry
            return entry
        }
        guard let entry else {
            return nil
        }
        
        let id = query.identity.id
        let elapsed = UInt32(clamping: max(0, (now - entry.stored).components.seconds))
        var wire = entry.wire
        wire[0] = UInt8(id >> 8)
        wire[1] = UInt8(id & 0xFF)
        wire.replaceSubrange(DNSLimits.headerLength..<DNSLimits.headerLength + name.count, with: name)
        for (offset, ttl) in zip(entry.ttlOffsets, entry.ttls) {
            let remaining = ttl > elapsed ? ttl - elapsed : 0
            wire.writeTTL(remaining, at: offset)
        }
        return wire
    }
    
    // MARK: - Store
    
    /// Keeps `response` under `key` when it meets every store rule; returns whether it did.
    ///
    /// A full cache first drops an expired entry, else the least recently used one, so the
    /// bound holds under a flood of distinct names.
    @discardableResult
    public func store(_ response: DNSCheckedResponse, for key: Key, now: ContinuousClock.Instant = .now) -> Bool {
        guard let candidate = Self.entry(response, key: key, now: now) else {
            return false
        }
        return state.withLock { state in
            guard !state.isClosed else {
                return false
            }
            if state.entries[key] == nil, state.entries.count >= DNSCacheLimits.maximumEntries {
                var victim: Key?
                var oldest = UInt64.max
                for (held, entry) in state.entries {
                    if now >= entry.expiry {
                        victim = held
                        break
                    }
                    if entry.lastUse <= oldest {
                        oldest = entry.lastUse
                        victim = held
                    }
                }
                if let victim {
                    state.entries[victim] = nil
                }
            }
            state.useCounter &+= 1
            var entry = candidate
            entry.lastUse = state.useCounter
            state.entries[key] = entry
            return true
        }
    }
    
    /// The entry for `checked`, or `nil` when a store rule refuses it. Pure, so the lock
    /// is held for the insert only.
    private static func entry(_ checked: DNSCheckedResponse, key: Key, now: ContinuousClock.Instant) -> Entry? {
        let response = checked.wire
        let message = checked.message
        let header = message.header
        guard header.isResponse, header.opcode == 0, header.responseCode == 0, !header.isTruncated,
              header.recursionDesired == key.recursionDesired,
              header.checkingDisabled == key.checkingDisabled,
              !message.answers.isEmpty,
              response.count <= DNSCacheLimits.maximumEntryLength
        else {
            return nil
        }
        // Whatever the caller passes, the entry must answer exactly the question of its key.
        guard let question = message.question,
              question.name.foldedWireLabels == key.name,
              question.type.rawValue == key.type,
              question.recordClass.rawValue == key.recordClass
        else {
            return nil
        }
        // An EDNS query is answered with an OPT record; one without it is not this key's answer.
        guard key.optFlags == nil || message.opt != nil else {
            return nil
        }
        let responseDNSSEC: Bool
        if let opt = message.opt {
            // An option is bound to the exchange that carried it, and a non-zero extended
            // RCODE (BADVERS and the like) is an error that the header code does not show.
            guard case .opaque(let options) = opt.data, options.isEmpty, opt.ttl >> 24 == 0,
                  key.optFlags != nil
            else {
                return nil
            }
            responseDNSSEC = opt.ttl & 0x8000 != 0
        } else {
            responseDNSSEC = false
        }
        // RFC 3225: a responder copies the DO bit. One that does not is not the answer to this key.
        guard key.optFlags == nil || responseDNSSEC == key.wantsDNSSEC else {
            return nil
        }
        
        let counted = (message.answers + message.authorities + message.additionals).filter { $0.type != .opt }
        guard counted.count == message.ttlOffsets.count else {
            return nil
        }
        var ttls: [UInt32] = []
        ttls.reserveCapacity(counted.count)
        var shortest = DNSCacheLimits.maximumTTL
        for record in counted {
            // RFC 2181 §8: a TTL with the top bit set reads as 0. A zero TTL is a request not to cache.
            guard record.ttl > 0, record.ttl <= 0x7FFFFFFF else {
                return nil
            }
            let capped = min(record.ttl, DNSCacheLimits.maximumTTL)
            ttls.append(capped)
            shortest = min(shortest, capped)
        }
        guard message.ttlOffsets.allSatisfy({ $0 >= DNSLimits.headerLength && $0 + 4 <= response.count }) else {
            return nil
        }
        return Entry(
            wire: response,
            nameLength: question.name.wireLabels.count,
            ttlOffsets: message.ttlOffsets,
            ttls: ttls,
            stored: now,
            expiry: now + .seconds(shortest),
            lastUse: 0
        )
    }
}
