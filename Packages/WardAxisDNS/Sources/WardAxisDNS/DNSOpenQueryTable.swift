//
//  DNSOpenQueryTable.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The queries one TCP flow has sent and not yet answered, and the counters that decide when
/// the flow must close. Every call takes `now`, and the relay holds the table under one lock.
/// A response is matched and removed in one call, so two answers cannot take one query.
///
/// `Context` is what the answer path needs back, kept with its entry. The per-flow cap bounds it.
public struct DNSOpenQueryTable<Context: Sendable>: Sendable {
    /// Why a flow must close, or that it need not.
    public enum Verdict: Sendable, Equatable {
        case keepOpen
        /// The oldest open query has had no answer for the exchange timeout.
        case queryTimedOut
        /// Too many answers failed the exchange check.
        case tooManyRejections
        /// The client sent its last query and every one is answered.
        case clientFinished
        /// Nothing is open and no complete message arrived for the idle timeout.
        case idle
    }
    
    /// What a response did to the open queries.
    public enum Answer: Sendable {
        /// The response answers the query it matched, which is now closed.
        case answered(Context, DNSCheckedResponse)
        /// The query matched and is closed, but the answers do not fit. A stream can't be
        /// spoofed off-path, so that query fails alone; not counted as a rejection.
        case unfit(Context)
    }
    
    private struct Entry {
        let identity: DNSQueryIdentity
        let context: Context
        let deadline: ContinuousClock.Instant
    }
    
    private let inFlightLimit: Int
    private let exchangeTimeout: Duration
    private let idleTimeout: Duration
    private let rejectionLimit: Int
    private var entries: [Entry] = []
    private var rejected = 0
    private var clientFinished = false
    private var lastActivity: ContinuousClock.Instant
    
    public init(
        now: ContinuousClock.Instant,
        inFlightLimit: Int = DNSProxyLimits.maximumInFlightPerFlow,
        exchangeTimeout: Duration = DNSProxyLimits.exchangeTimeout,
        idleTimeout: Duration = DNSProxyLimits.idleTimeout,
        rejectionLimit: Int = DNSProxyLimits.maximumRejectedResponses
    ) {
        self.inFlightLimit = inFlightLimit
        self.exchangeTimeout = exchangeTimeout
        self.idleTimeout = idleTimeout
        self.rejectionLimit = rejectionLimit
        lastActivity = now
    }
    
    public var count: Int {
        entries.count
    }
    
    /// Records a forwarded query. `false` at the per-flow cap.
    public mutating func open(_ identity: DNSQueryIdentity, context: Context, now: ContinuousClock.Instant) -> Bool {
        guard entries.count < inFlightLimit else { return false }
        entries.append(Entry(identity: identity, context: context, deadline: now + exchangeTimeout))
        return true
    }
    
    /// `true` when a query with this ID and question is already open. A response carries no
    /// more than that, so it could not tell the two apart.
    public func isOpen(_ identity: DNSQueryIdentity) -> Bool {
        entries.contains { $0.identity == identity }
    }
    
    /// Removes the open query `response` answers and returns its context, with the checked
    /// response or as ``Answer/unfit(_:)``. A response that matches no open query counts as
    /// a rejection and throws why. The shape check is bounded, so it may run under a lock.
    @discardableResult
    public mutating func answer(_ response: DNSResponseIdentity) throws(DNSExchangeRejection) -> Answer {
        let index: Int
        do throws(DNSExchangeRejection) {
            index = try response.matchQuestion(among: entries.map(\.identity))
        } catch {
            rejected += 1
            throw error
        }
        let entry = entries.remove(at: index)
        do throws(DNSExchangeRejection) {
            try DNSAnswerShape.validate(response.message)
        } catch {
            return .unfit(entry.context)
        }
        return .answered(entry.context, DNSCheckedResponse(wire: response.wire, message: response.message))
    }
    
    /// Counts a frame that never reached ``answer(_:)``: it did not parse or was no response.
    public mutating func noteRejection() {
        rejected += 1
    }
    
    /// A whole message crossed the flow in either direction. A partial chunk does not
    /// count: a peer that sends one byte at a time must not hold the flow open.
    public mutating func noteFrame(now: ContinuousClock.Instant) {
        lastActivity = now
    }
    
    public mutating func noteClientFinished() {
        clientFinished = true
    }
    
    /// Empties the table and returns how many queries were open, so the caller can give
    /// that many reservations back.
    public mutating func removeAll() -> Int {
        defer { entries = [] }
        return entries.count
    }
    
    /// Empties the table and returns the context of every query that was open, oldest first, so
    /// the caller can answer each one before it closes the flow. Bounded by the per-flow cap.
    public mutating func drainOpen() -> [Context] {
        defer { entries = [] }
        return entries.map(\.context)
    }
    
    /// The decision to close, as a pure function of the table and `now`.
    public func verdict(now: ContinuousClock.Instant) -> Verdict {
        if rejected >= rejectionLimit {
            return .tooManyRejections
        }
        if let oldest = entries.first, now >= oldest.deadline {
            return .queryTimedOut
        }
        guard entries.isEmpty else { return .keepOpen }
        if clientFinished {
            return .clientFinished
        }
        if now - lastActivity >= idleTimeout {
            return .idle
        }
        return .keepOpen
    }
}
