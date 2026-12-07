//
//  DNSPolicyLifecycle.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import WardAxisDNS
import WardAxisPolicy

/// The start, update and stop path of a DNS proxy provider (ADR 0033 D6).
///
/// Trust boundary: TB10 for ``decide(_:application:)``, TB4 for the configuration that the
/// other calls take. It mirrors ``FilterLifecycle``: control calls run one at a time and
/// decode outside the lock that ``decide(_:application:)`` takes, so a query never waits
/// for a document. A refused or removed policy swaps in a new decider, as a store never
/// drops its snapshot.
///
/// One instance serves one provider session: the provider creates its own, so no state
/// outlives a stop (ADR 0030 D2 allows a shared slot for process-lifetime objects only).
public final class DNSPolicyLifecycle: Sendable {
    private struct Running: Sendable {
        let decider: DNSQueryDecider
        let auditBuffer: AuditVerdictBuffer
    }
    
    private let control = Mutex<Running?>(nil)
    private let active = Mutex<DNSQueryDecider?>(nil)
    
    public init() {}
    
    /// The buffer of the running provider; `nil` when stopped. A reset keeps it.
    public var auditBuffer: AuditVerdictBuffer? {
        control.withLock { $0?.auditBuffer }
    }
    
    /// Replaces any running state with a new decider that holds the start policy: the saved
    /// document, the audit baseline when none is saved, or nothing when it is refused.
    @discardableResult
    public func start(_ document: ProviderPolicyDocument) -> ProviderPolicyLoader.Outcome {
        control.withLock { running in
            let decider = DNSQueryDecider()
            // Published before the swap, so no query meets a store that was meant to hold a policy.
            let outcome = ProviderPolicyLoader.load(document, into: decider.store)
            install(decider, into: &running)
            return outcome
        }
    }
    
    /// Starts with an empty store, so every query is blocked until a policy is published.
    /// For a provider that cannot read its configuration at all: it must not run open.
    public func startDenyingAll() {
        control.withLock { running in
            install(DNSQueryDecider(), into: &running)
        }
    }
    
    /// Applies a changed configuration; `nil` when stopped, so a late change never restarts the provider.
    @discardableResult
    public func update(_ document: ProviderPolicyDocument) -> ProviderPolicyLoader.UpdateOutcome? {
        control.withLock { running in
            guard let current = running else {
                return nil
            }
            let outcome = ProviderPolicyLoader.update(document, into: current.decider.store)
            switch outcome {
            case .saved, .unchanged, .replayRefused:
                break
            case .resetToBaseline, .refused:
                let replacement = DNSQueryDecider(auditBuffer: current.auditBuffer)
                if outcome == .resetToBaseline {
                    ProviderPolicyLoader.load(.absent, into: replacement.store)
                }
                install(replacement, into: &running)
            }
            return outcome
        }
    }
    
    /// Returns the buffer for its last drain; `nil` when it was not running.
    @discardableResult
    public func stop() -> AuditVerdictBuffer? {
        control.withLock { running in
            defer { running = nil }
            active.withLock { $0 = nil }
            return running?.auditBuffer
        }
    }
    
    /// The policy for one query from `application`, or `nil` when the provider is not
    /// running; the caller drops the query. Build it once per query and decide the
    /// question and the answer's aliases on it.
    public func decision(for application: FlowApplication) -> DNSQueryDecision? {
        guard let decider = active.withLock({ $0 }) else {
            return nil
        }
        // Current while this decider is the one in force: a refused or reset policy installs
        // another, and a stop installs none.
        return DNSQueryDecision(decider: decider, application: application) { [self] in
            active.withLock { $0 === decider }
        }
    }
    
    /// `nil` when the provider is not running; the caller drops the query.
    public func decide(_ query: DNSMessage, application: FlowApplication) -> DNSQueryVerdict? {
        decision(for: application)?.decide(query)
    }
    
    /// Call with `control` held, after `decider` holds its policy: queries switch to it at once.
    private func install(_ decider: DNSQueryDecider, into running: inout Running?) {
        running = Running(decider: decider, auditBuffer: decider.auditBuffer)
        active.withLock { $0 = decider }
    }
}
