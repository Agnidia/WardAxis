//
//  FilterLifecycle.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import WardAxisPolicy

/// The start, update and stop path of a content filter provider (ADR 0027 D2, ADR 0028).
///
/// Trust boundary: TB10 for ``decide(_:)``, TB4 for the configuration that the other
/// calls take. Control calls run one at a time and decode outside the lock that
/// ``decide(_:)`` takes, so a flow never waits for a document.
public final class FilterLifecycle: Sendable {
    private struct Running: Sendable {
        let decider: FlowDecider
        let resolver: AuditTokenIdentityResolver
        let auditBuffer: AuditVerdictBuffer
    }
    
    private let makeResolver: @Sendable () -> AuditTokenIdentityResolver
    private let control = Mutex<Running?>(nil)
    private let active = Mutex<FlowDecider?>(nil)
    
    /// What the provider reports to the app. Written only under the control lock, and read
    /// under its own lock, so ``decide(_:)`` never meets it.
    public let diagnostics: ProviderDiagnosticsRecorder
    
    /// `makeResolver` runs on every start, so a restart never keeps the identity cache.
    public init(
        diagnostics: ProviderDiagnosticsRecorder = ProviderDiagnosticsRecorder(),
        makeResolver: @escaping @Sendable () -> AuditTokenIdentityResolver
    ) {
        self.diagnostics = diagnostics
        self.makeResolver = makeResolver
    }
    
    /// The buffer of the running filter; `nil` when stopped. A reset keeps it.
    public var auditBuffer: AuditVerdictBuffer? {
        control.withLock { $0?.auditBuffer }
    }
    
    /// Replaces any running state with a new decider that holds the start policy (F9).
    @discardableResult
    public func start(vendorConfiguration: [String: Any]?) -> FilterPolicyLoader.Outcome {
        control.withLock { running in
            let resolver = makeResolver()
            let decider = FlowDecider(resolver: resolver)
            // Published before the swap, so no flow meets a store that was meant to hold a policy.
            let outcome = FilterPolicyLoader.load(vendorConfiguration: vendorConfiguration, into: decider.store)
            install(decider, resolver: resolver, auditBuffer: decider.auditBuffer, into: &running)
            diagnostics.recordStart(outcome, snapshot: decider.store.current)
            return outcome
        }
    }
    
    /// Applies a changed configuration; `nil` when stopped, so a late change never restarts the filter.
    @discardableResult
    public func update(vendorConfiguration: [String: Any]?) -> FilterPolicyLoader.UpdateOutcome? {
        control.withLock { running in
            guard let current = running else {
                return nil
            }
            let outcome = FilterPolicyLoader.update(vendorConfiguration: vendorConfiguration, into: current.decider.store)
            switch outcome {
            case .vendor, .unchanged, .replayRefused:
                break
            case .resetToBaseline, .refused:
                let replacement = FlowDecider(resolver: current.resolver, auditBuffer: current.auditBuffer)
                if outcome == .resetToBaseline {
                    FilterPolicyLoader.load(vendorConfiguration: nil, into: replacement.store)
                }
                install(replacement, resolver: current.resolver, auditBuffer: current.auditBuffer, into: &running)
            }
            diagnostics.recordUpdate(outcome, snapshot: running?.decider.store.current)
            return outcome
        }
    }
    
    /// Returns the buffer for its last drain; `nil` when it was not running.
    @discardableResult
    public func stop() -> AuditVerdictBuffer? {
        control.withLock { running in
            defer { running = nil }
            active.withLock { $0 = nil }
            // The recorder is shared by every provider of the process (ADR 0030 D2): a late
            // stop of an idle lifecycle must not report a running filter as stopped.
            if running != nil {
                diagnostics.recordStop()
            }
            return running?.auditBuffer
        }
    }
    
    /// Stops after the system refused to start the filter. The failure is recorded under the
    /// control lock, so no update or stop can interleave between the two writes.
    public func stopAfterFailedStart() {
        control.withLock { running in
            defer { running = nil }
            active.withLock { $0 = nil }
            diagnostics.recordStartFailure()
        }
    }
    
    /// Call with `control` held, after `decider` holds its policy: flows switch to it at once.
    private func install(
        _ decider: FlowDecider,
        resolver: AuditTokenIdentityResolver,
        auditBuffer: AuditVerdictBuffer,
        into running: inout Running?
    ) {
        running = Running(decider: decider, resolver: resolver, auditBuffer: auditBuffer)
        active.withLock { $0 = decider }
    }
    
    /// `nil` when no filter runs; the caller drops the flow.
    public func decide(_ observation: FilterFlowObservation) -> PolicyVerdict? {
        active.withLock { $0 }?.decide(observation)
    }
}
