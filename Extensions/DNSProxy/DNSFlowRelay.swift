//
//  DNSFlowRelay.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Network
import NetworkExtension
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisTelemetry

/// Where a query was sent, as far as an answer depends on it. The same private address can
/// sit behind a VPN and behind the LAN (split DNS), so the interface is part of the key;
/// `nil` is an interface the system did not report, which only matches itself.
struct DNSResolver: Hashable, Sendable {
    let endpoint: NWEndpoint
    let interface: String?
}

/// The cache and the order around it, shared by every flow of one provider.
typealias DNSResolverAnswers = DNSAnswerPath<DNSResolver>

extension NEAppProxyFlow {
    func resolver(_ endpoint: NWEndpoint) -> DNSResolver {
        DNSResolver(endpoint: endpoint, interface: networkInterface.map { String(cString: nw_interface_get_name($0)) })
    }
}

/// One accepted flow, relayed to the resolver the policy names or else the one it was
/// addressed to.
///
/// The relays hold only what needs NetworkExtension or Network: the flow and its upstream
/// connections. The rules that bound them (caps, admission, timeouts) live in `WardAxisDNS`.
protocol DNSFlowRelay: Sendable {
    /// Runs until the flow ends, fails, or the task is cancelled.
    func run() async
    
    /// Closes the flow and every upstream connection. Safe to call more than once and from any thread.
    func close()
}

/// The fixed names ``reportDrop(_:counter:statistics:logger:)`` logs for drops that have no
/// error value of their own. One name per cause, so both relays count a cause under one key and
/// the log checks match it.
enum DNSDropReason {
    static let overFlowCap = "overFlowCap"
    static let overGlobalBudget = "overGlobalBudget"
    static let policyNotRunning = "policyNotRunning"
    static let upstreamChanged = "upstreamChanged"
    static let upstreamUnusable = "upstreamUnusable"
    static let unframeable = "unframeable"
}

/// Reports one refused message or failed exchange; the reason is a fixed name.
func reportDrop(_ reason: String, counter: DNSProxyStatistics.Counter, statistics: DNSProxyStatistics, logger: Log) {
    statistics.count(counter)
    if statistics.firstSighting(of: reason) {
        logger.warning("DNS message dropped: \(reason)", privacy: .public)
    }
}

/// Reports one query that policy denied. The line is a fixed string: no name, no address, no
/// rule or policy identifier, so the log shows that blocking works and nothing about what
/// was looked up (ADR 0033 D8). One line per run; the counter has the total.
func reportBlock(statistics: DNSProxyStatistics, logger: Log) {
    statistics.count(.blocked)
    if statistics.firstSighting(of: "blocked") {
        logger.info("DNS query blocked", privacy: .public)
    }
}

/// Counts a cache store, whether or not the reply could be written.
func reportStored(_ outcome: DNSAnswerOutcome, statistics: DNSProxyStatistics) {
    if outcome.contains(.stored) {
        statistics.count(.cacheStores)
    }
}

/// Counts a reply that reached the requester.
func reportServed(_ outcome: DNSAnswerOutcome, statistics: DNSProxyStatistics, logger: Log) {
    if outcome.contains(.answered) {
        statistics.count(.answered)
    }
    if outcome.contains(.cacheHit) {
        statistics.count(.cacheHits)
    }
    if outcome.contains(.aliasBlocked) {
        statistics.count(.aliasesBlocked)
    }
    if !outcome.isDisjoint(with: [.blocked, .aliasBlocked, .policyChanged]) {
        reportBlock(statistics: statistics, logger: logger)
    }
}
