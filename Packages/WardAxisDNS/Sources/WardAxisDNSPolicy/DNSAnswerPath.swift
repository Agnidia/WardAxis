//
//  DNSAnswerPath.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import WardAxisDNS

/// What a relay counts for one reply. A flag set here is a fact about the reply, so the
/// relay holds no policy of its own.
public struct DNSAnswerOutcome: OptionSet, Sendable {
    public let rawValue: Int
    
    public init(rawValue: Int) {
        self.rawValue = rawValue
    }
    
    /// Policy denied the question; the reply is NXDOMAIN and no cache was read.
    public static let blocked = DNSAnswerOutcome(rawValue: 1 << 0)
    /// Policy denied an alias of the answer; the reply is NXDOMAIN.
    public static let aliasBlocked = DNSAnswerOutcome(rawValue: 1 << 1)
    /// The reply is the resolver's answer.
    public static let answered = DNSAnswerOutcome(rawValue: 1 << 2)
    /// The reply came from the cache.
    public static let cacheHit = DNSAnswerOutcome(rawValue: 1 << 3)
    /// The resolver's answer went into the cache. Set with `aliasBlocked` too: the cache is
    /// shared and the alias check depends on the app.
    public static let stored = DNSAnswerOutcome(rawValue: 1 << 4)
    /// The policy that decided the question is no longer in force, so the answer was replaced
    /// with NXDOMAIN: what the deny-all policy that replaced it would say.
    public static let policyChanged = DNSAnswerOutcome(rawValue: 1 << 5)
}

/// The bytes to send to the requester and what to count for them.
public struct DNSAnswerReply: Sendable {
    public let wire: [UInt8]
    public let outcome: DNSAnswerOutcome
}

/// The order of an exchange (ADR 0035 D1), as one synchronous value a relay calls around
/// its I/O. The relay owns sockets, deadlines and counters; this type owns the order
/// that decides what a requester may be told:
///
/// 1. The question is decided. A block is answered with NXDOMAIN and the cache is never read.
/// 2. The cache is read. A hit passes the exchange check again; a failure evicts the entry
///    and is a miss.
/// 3. A hit, like an upstream answer, has its aliases decided for this application.
/// 4. A fresh answer is stored before its alias check, because the check depends on the
///    app and the cache is shared.
public final class DNSAnswerPath<Resolver: Hashable & Sendable>: Sendable {
    public enum Preparation: Sendable {
        /// Answered here: send `reply` and go no further.
        case reply(DNSAnswerReply)
        /// Ask the resolver. Hand `key` to ``DNSAnswerPath/complete(_:key:query:decision:now:)``
        /// with its answer; `nil` is a query that bypasses the cache. `cacheRejection` names
        /// why a cached answer was refused and evicted, for the relay to count.
        case forward(key: DNSCacheKey<Resolver>?, cacheRejection: DNSExchangeRejection?)
    }
    
    typealias SelfCheck = @Sendable ([UInt8], DNSQueryIdentity) throws(DNSExchangeRejection) -> DNSCheckedResponse
    
    let cache = DNSAnswerCache<Resolver>()
    private let selfCheck: SelfCheck
    
    public init() {
        selfCheck = { wire, identity throws(DNSExchangeRejection) in try DNSExchangeCheck.response(wire, to: identity) }
    }
    
    /// A seam for a test to make the self-check of a hit fail, which a sound cache never does.
    init(selfCheck: @escaping SelfCheck) {
        self.selfCheck = selfCheck
    }
    
    /// Drops every cached answer and refuses new ones, so none outlives the provider's
    /// session, not even one a late exchange delivers after the stop.
    public func removeAll() {
        cache.removeAll()
    }
    
    /// Accepts answers again; a provider that starts again calls it before it takes flows.
    public func reopen() {
        cache.reopen()
    }
    
    /// Steps 1 to 3 for `query`. `identityIsOpen` is `true` when a query with the same ID
    /// and question is already unanswered on the same stream: a response could not be told
    /// from the other's, so this query bypasses the cache.
    public func prepare(
        _ query: DNSAdmittedQuery,
        resolver: Resolver,
        transport: DNSTransport,
        decision: DNSQueryDecision,
        identityIsOpen: Bool = false,
        now: ContinuousClock.Instant = .now
    ) -> Preparation {
        if case .block = decision.decide(query.message) {
            return .reply(DNSAnswerReply(wire: DNSBlockedResponse.nxdomain(answering: query), outcome: .blocked))
        }
        guard !identityIsOpen, let key = DNSAnswerCache<Resolver>.key(for: query, resolver: resolver) else {
            return .forward(key: nil, cacheRejection: nil)
        }
        guard let cached = cache.lookup(key, answering: query, transport: transport, now: now) else {
            return .forward(key: key, cacheRejection: nil)
        }
        let checked: DNSCheckedResponse
        do throws(DNSExchangeRejection) {
            checked = try selfCheck(cached, query.identity)
        } catch {
            cache.remove(key)
            return .forward(key: key, cacheRejection: error)
        }
        return .reply(reply(checked, query: query, decision: decision, outcome: [.cacheHit]))
    }
    
    /// Steps 4 and 3 for the resolver's `checked` answer.
    ///
    /// The answer is stored first, since the cache does not depend on policy. When the
    /// decision is no longer current (the policy was refused, reset or stopped while the
    /// resolver answered) the reply is NXDOMAIN, never the answer: a late answer must not
    /// pass on a policy that was thrown away. A fresh answer is served with its TTLs capped
    /// as a cached one is, so a resolver cannot make a client keep it longer than the proxy would.
    public func complete(
        _ checked: DNSCheckedResponse,
        key: DNSCacheKey<Resolver>?,
        query: DNSAdmittedQuery,
        decision: DNSQueryDecision,
        now: ContinuousClock.Instant = .now
    ) -> DNSAnswerReply {
        let stored = key.map { cache.store(checked, for: $0, now: now) } ?? false
        let outcome: DNSAnswerOutcome = stored ? [.stored] : []
        guard decision.isCurrent else {
            return DNSAnswerReply(wire: DNSBlockedResponse.nxdomain(answering: query), outcome: outcome.union(.policyChanged))
        }
        return reply(checked.cappingTTLs(), query: query, decision: decision, outcome: outcome)
    }
    
    private func reply(_ checked: DNSCheckedResponse, query: DNSAdmittedQuery, decision: DNSQueryDecision, outcome: DNSAnswerOutcome) -> DNSAnswerReply {
        switch decision.decide(answer: checked.message) {
        case .forward:
            DNSAnswerReply(wire: checked.wire, outcome: outcome.union(.answered))
        case .block:
            DNSAnswerReply(wire: DNSBlockedResponse.nxdomain(answering: query), outcome: outcome.subtracting(.cacheHit).union(.aliasBlocked))
        }
    }
}
