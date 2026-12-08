//
//  DNSProxyStatistics.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization

/// Counters for the stop-time summary and the first sighting of each drop reason.
///
/// A name, an address or a byte of a message never enters here: a counter has a fixed
/// name, and a reason is the fixed `logName` of a rejection.
final class DNSProxyStatistics: Sendable {
    enum Counter: String, CaseIterable, Sendable {
        case flowsAccepted
        case flowsRefused
        /// A flow the provider closed because it went over a cap: too many unanswered TCP
        /// queries, or too many answers that failed the exchange check.
        case flowsClosedOverCap
        case answered
        /// An answer served from the cache. It counts as `answered` too.
        case cacheHits
        case cacheStores
        /// An answer that a CNAME target made policy deny, replaced with NXDOMAIN. Also `blocked`.
        case aliasesBlocked
        case blocked
        case queriesDropped
        case responsesDropped
        case upstreamFailures
        case timeouts
        /// A try after the first, sent because the one before failed or timed out. At most
        /// `maximumAttempts - 1` per query.
        case retries
        /// A call to apply a policy document during the session, whatever its answer, busy, not
        /// running and too large included (ADR 0033 D6b). A count that keeps rising with no change
        /// made by the app is a loop.
        case applies
    }
    
    private struct State {
        var counts: [Counter: Int] = [:]
        var seenReasons: Set<String> = []
    }
    
    private let state = Mutex(State())
    
    func count(_ counter: Counter, by amount: Int = 1) {
        state.withLock { $0.counts[counter, default: 0] += amount }
    }
    
    /// Returns `true` the first time `reason` is seen, so a log line is written once per reason
    /// and a flood of malformed messages cannot flood the log.
    func firstSighting(of reason: String) -> Bool {
        state.withLock { $0.seenReasons.insert(reason).inserted }
    }
    
    var summary: String {
        let counts = state.withLock(\.counts)
        return Counter.allCases.map { "\($0.rawValue)=\(counts[$0, default: 0])" }.joined(separator: " ")
    }
}
