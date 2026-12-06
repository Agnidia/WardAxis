//
//  DNSFlowRelay.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisTelemetry

/// One accepted flow, relayed to the resolver it was addressed to.
///
/// The relays hold only what needs NetworkExtension or Network: the flow and its upstream
/// connections. The rules that bound them (caps, admission, timeouts) live in `WardAxisDNS`.
protocol DNSFlowRelay: Sendable {
    /// Runs until the flow ends, fails, or the task is cancelled.
    func run() async
    
    /// Closes the flow and every upstream connection. Safe to call more than once and from any thread.
    func close()
}

/// Reports one refused message or failed exchange; the reason is a fixed name.
func reportDrop(_ reason: String, counter: DNSProxyStatistics.Counter, statistics: DNSProxyStatistics, logger: Log) {
    statistics.count(counter)
    if statistics.firstSighting(of: reason) {
        logger.warning("DNS message dropped: \(reason)", privacy: .public)
    }
}
