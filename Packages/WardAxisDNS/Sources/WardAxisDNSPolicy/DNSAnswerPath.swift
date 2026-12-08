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

/// The order of an exchange (ADR 0035 D1), with no I/O; the relay owns sockets and counters.
/// The steps, in order: decide the question (a block skips the cache); read the cache, where
/// a hit must pass the exchange check again or is evicted; decide the aliases of the answer,
/// which is stored before that check because the cache is shared across applications.
public final class DNSAnswerPath<Resolver: Hashable & Sendable>: Sendable {
    public enum Preparation: Sendable {
        /// Answered here: send `reply` and go no further.
        case reply(DNSAnswerReply)
        /// Ask the resolver. Hand `key` to ``DNSAnswerPath/complete(_:key:answeredBy:query:decision:now:)``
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
    
    /// Stores and decides the `checked` answer that `answeredBy` gave. It is stored only when
    /// `answeredBy` is the resolver `key` was built for: a failover resolver's answer is served
    /// but never stands under another resolver's key (ADR 0037 D4). A decision that is no
    /// longer current gets NXDOMAIN, so a late answer never passes a discarded policy. TTLs are
    /// capped as for a cached answer.
    public func complete(
        _ checked: DNSCheckedResponse,
        key: DNSCacheKey<Resolver>?,
        answeredBy: Resolver,
        query: DNSAdmittedQuery,
        decision: DNSQueryDecision,
        now: ContinuousClock.Instant = .now
    ) -> DNSAnswerReply {
        let storeKey = key.flatMap { $0.resolver == answeredBy ? $0 : nil }
        let stored = storeKey.map { cache.store(checked, for: $0, now: now) } ?? false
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
