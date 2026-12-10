//
//  TunnelStatistics.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import WardAxisDNSPolicy
import WardAxisTelemetry

/// Counters for the stop-time summary and the first sighting of each drop reason.
///
/// A name, an address or a byte of a packet never enters here: a counter has a fixed name, and a
/// reason is the fixed `logName` of a rejection. Logs are the only output; nothing is stored.
final class TunnelStatistics: Sendable {
    enum Counter: String, CaseIterable, Sendable {
        case packetsRead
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
        case retries
        /// An answer too large for the tunnel's MTU, replaced with SERVFAIL.
        case answersTooLarge
        /// A document applied to the policy during the session, whatever its outcome.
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
    
    /// Counts a refused packet or query and logs its reason once per run, as a fixed name.
    func drop(_ reason: String, counter: Counter = .queriesDropped, logger: Log) {
        count(counter)
        if firstSighting(of: reason) {
            logger.warning("Tunnel message dropped: \(reason)", privacy: .public)
        }
    }
    
    /// Counts a query that policy denied. The line is fixed: it shows that blocking works and
    /// nothing about what was looked up.
    func block(logger: Log) {
        count(.blocked)
        if firstSighting(of: "blocked") {
            logger.info("DNS query blocked", privacy: .public)
        }
    }
    
    /// Counts a cache store, whether or not the reply could be written.
    func stored(_ outcome: DNSAnswerOutcome) {
        if outcome.contains(.stored) {
            count(.cacheStores)
        }
    }
    
    /// Counts a reply that reached the requester.
    func served(_ outcome: DNSAnswerOutcome, logger: Log) {
        if outcome.contains(.answered) {
            count(.answered)
        }
        if outcome.contains(.cacheHit) {
            count(.cacheHits)
        }
        if outcome.contains(.aliasBlocked) {
            count(.aliasesBlocked)
        }
        if !outcome.isDisjoint(with: [.blocked, .aliasBlocked, .policyChanged]) {
            block(logger: logger)
        }
    }
    
    /// Returns `true` the first time `reason` is seen, so a flood of malformed packets cannot
    /// flood the log.
    func firstSighting(of reason: String) -> Bool {
        state.withLock { $0.seenReasons.insert(reason).inserted }
    }
    
    var summary: String {
        let counts = state.withLock(\.counts)
        return Counter.allCases.map { "\($0.rawValue)=\(counts[$0, default: 0])" }.joined(separator: " ")
    }
}
