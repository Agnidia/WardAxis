//
//  DNSExchangeBudget.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization

/// A count of exchanges in flight across every flow, bounded by one global cap.
///
/// The per-flow cap alone does not bound the provider: the flow cap times the per-flow
/// cap is 16,384 exchanges, each with an upstream socket. A reservation that does not fit
/// fails at once and the caller drops the exchange.
public final class DNSExchangeBudget: Sendable {
    private let limit: Int
    private let used = Mutex(0)
    
    public init(limit: Int = DNSProxyLimits.maximumInFlightTotal) {
        self.limit = limit
    }
    
    public var inUse: Int {
        used.withLock { $0 }
    }
    
    /// `false` when the budget is spent.
    public func reserve() -> Bool {
        used.withLock { used in
            guard used < limit else { return false }
            used += 1
            return true
        }
    }
    
    /// Gives back `count` reservations. A release can never take the count below zero, so a
    /// double release cannot grant more budget than the limit.
    public func release(_ count: Int = 1) {
        used.withLock { $0 = max(0, $0 - count) }
    }
}
