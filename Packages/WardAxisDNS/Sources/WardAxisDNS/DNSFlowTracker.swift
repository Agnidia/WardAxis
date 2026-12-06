//
//  DNSFlowTracker.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization

/// The bookkeeping of one flow: close once, the upstream resources that must not outlive
/// it, the exchanges in flight, and when it last saw traffic.
///
/// Every operation is one lock, so a resource registered after `close()` is refused and
/// can never outlive the flow. The tracker holds no I/O: the relay cancels what `close()`
/// returns.
public final class DNSFlowTracker<Resource: Sendable>: Sendable {
    private struct State {
        var isClosed = false
        var inFlight = 0
        var nextToken = 0
        var resources: [Int: Resource] = [:]
        var lastActivity: ContinuousClock.Instant
    }
    
    private let slotLimit: Int
    private let state: Mutex<State>
    
    public init(slotLimit: Int = DNSProxyLimits.maximumInFlightPerFlow, now: ContinuousClock.Instant = .now) {
        self.slotLimit = slotLimit
        state = Mutex(State(lastActivity: now))
    }
    
    public var isClosed: Bool {
        state.withLock(\.isClosed)
    }
    
    public var inFlight: Int {
        state.withLock(\.inFlight)
    }
    
    /// Closes the flow. Returns the registered resources the first time and `nil` after, so
    /// only the first caller tears the flow down.
    public func close() -> [Resource]? {
        state.withLock { state in
            guard !state.isClosed else { return nil }
            state.isClosed = true
            defer { state.resources = [:] }
            return Array(state.resources.values)
        }
    }
    
    /// `false` at the per-flow cap or after `close()`.
    public func reserveSlot() -> Bool {
        state.withLock { state in
            guard !state.isClosed, state.inFlight < slotLimit else { return false }
            state.inFlight += 1
            return true
        }
    }
    
    public func releaseSlot() {
        state.withLock { $0.inFlight = max(0, $0.inFlight - 1) }
    }
    
    /// A token for `unregister`, or `nil` after `close()`.
    public func register(_ resource: Resource) -> Int? {
        state.withLock { state in
            guard !state.isClosed else { return nil }
            let token = state.nextToken
            state.nextToken += 1
            state.resources[token] = resource
            return token
        }
    }
    
    public func unregister(_ token: Int) {
        state.withLock { _ = $0.resources.removeValue(forKey: token) }
    }
    
    public func noteActivity(now: ContinuousClock.Instant = .now) {
        state.withLock { $0.lastActivity = now }
    }
    
    /// `true` when nothing is in flight and nothing arrived for `timeout`.
    public func isIdle(now: ContinuousClock.Instant = .now, timeout: Duration = DNSProxyLimits.idleTimeout) -> Bool {
        state.withLock { $0.inFlight == 0 && now - $0.lastActivity >= timeout }
    }
}
