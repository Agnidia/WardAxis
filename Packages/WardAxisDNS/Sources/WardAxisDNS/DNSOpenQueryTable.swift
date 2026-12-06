//
//  DNSOpenQueryTable.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The queries one TCP flow has sent and not yet seen answered, with the clock and the
/// counters that decide when the flow must close.
///
/// A value type with no clock of its own: every call takes `now`, so a test sets the time
/// and the relay keeps the table under one lock. A response is matched and removed in one
/// call, so two answers cannot take the same query.
public struct DNSOpenQueryTable: Sendable {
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
    
    private struct Entry {
        let identity: DNSQueryIdentity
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
    public mutating func open(_ identity: DNSQueryIdentity, now: ContinuousClock.Instant) -> Bool {
        guard entries.count < inFlightLimit else { return false }
        entries.append(Entry(identity: identity, deadline: now + exchangeTimeout))
        return true
    }
    
    /// Removes the open query `response` answers. A response that answers none counts as a
    /// rejection and throws why.
    public mutating func answer(_ response: DNSResponseIdentity) throws(DNSExchangeRejection) {
        let index: Int
        do throws(DNSExchangeRejection) {
            index = try response.match(among: entries.map(\.identity))
        } catch {
            rejected += 1
            throw error
        }
        entries.remove(at: index)
    }
    
    /// Counts an answer that never reached ``answer(_:)`` because it did not parse.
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
