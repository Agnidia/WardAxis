//
//  DNSProxySession.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import Synchronization
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisFilter
import WardAxisPolicy
import WardAxisTelemetry

/// One start of the provider (ADR 0033 D6b, D7).
///
/// Trust boundary: TB4, the stored policy, and TB2, the documents the app sends. ``start(completionHandler:)``
/// loads the stored policy before any flow opens, then registers with the inbox, so a document
/// is never applied to a provider whose flows are not yet decided. ``stop()`` withdraws the
/// registration and waits for an apply in progress, so nothing is applied or stored after a stop.
///
/// Fail closed: a stored policy that cannot be read, or that the loader refuses, blocks every query
/// until the app sends a valid document. The provider takes the policy only from the app's documents
/// and its own store: macOS never returns the app's `providerConfiguration` to it.
///
/// Policy outcomes are logged `.private` when they hold an issuer-chosen identifier.
final class DNSProxySession: Sendable {
    private static let logger = Log(category: .dns)
    
    private let policy: DNSPolicyLifecycle
    private let store: DNSPolicyStore
    private let statistics: DNSProxyStatistics
    private let flows: DNSFlowRegistry
    private let drain: AuditVerdictDrain
    private let inbox: DNSPolicyInbox
    
    private enum Phase {
        case idle
        case starting
        case running(DNSPolicyInbox.Registration, callsAtStart: Int)
        case stopped
    }
    
    /// Taken only for a state change, never while a flow or the inbox is called.
    private let phase = Mutex(Phase.idle)
    
    init(
        policy: DNSPolicyLifecycle,
        store: DNSPolicyStore,
        statistics: DNSProxyStatistics,
        flows: DNSFlowRegistry,
        drain: AuditVerdictDrain,
        inbox: DNSPolicyInbox
    ) {
        self.policy = policy
        self.store = store
        self.statistics = statistics
        self.flows = flows
        self.drain = drain
        self.inbox = inbox
    }
    
    /// The system calls `completionHandler` once, and the provider takes no flow before it. The load is one
    /// bounded read of a small file, so nothing here waits on another process. A stop that came first
    /// wins: nothing is opened or registered after it.
    func start(completionHandler: @escaping @Sendable (Error?) -> Void) {
        guard beginStart() else {
            completionHandler(nil)
            return
        }
        Self.log(policy.start(from: store))
        // The check and the open are one step under the lock, so a stop cannot fall between them.
        guard openFlowsUnlessStopped() else {
            completionHandler(nil)
            return
        }
        if let buffer = policy.auditBuffer {
            drain.start(buffer)
        }
        // After the policy runs: a call that came earlier read as not running, and the app asks again.
        let callsAtStart = inbox.callCount
        let registered = inbox.register { [self] document in apply(document) }
        let stopped = phase.withLock { phase -> Bool in
            guard case .starting = phase else { return true }
            phase = .running(registered, callsAtStart: callsAtStart)
            return false
        }
        if stopped {
            // A stop came between the check and the registration: take the entry back.
            inbox.clear(registered)
        } else {
            Self.logger.info("DNS proxy started", privacy: .public)
        }
        completionHandler(nil)
    }
    
    /// Returns when no apply is in progress. Call before the lifecycle, the drain and the flows are stopped.
    /// The wait for the inbox is for one apply at most: a bounded decode and one small file write.
    func stop() {
        let previous = phase.withLock { phase -> Phase in
            defer { phase = .stopped }
            return phase
        }
        if case .running(let registered, let callsAtStart) = previous {
            // Only this session's entry goes, since a later session may already have registered its own.
            inbox.clear(registered)
            statistics.count(.applies, by: inbox.callCount - callsAtStart)
        }
    }
    
    private func beginStart() -> Bool {
        phase.withLock { phase in
            guard case .idle = phase else { return false }
            phase = .starting
            return true
        }
    }
    
    private func openFlowsUnlessStopped() -> Bool {
        phase.withLock { phase in
            guard case .starting = phase else { return false }
            flows.open()
            return true
        }
    }
    
    // MARK: - Apply
    
    /// Runs inside the inbox's lock, one document at a time. Nothing here logs the document.
    private func apply(_ document: Data) -> DNSPolicyApplyOutcome {
        let result = policy.apply(document, persistingTo: store)
        Self.log(result)
        return result.outcome
    }
    
    // MARK: - Log
    
    private static func log(_ start: DNSPolicyLifecycle.StoredStart) {
        switch start {
        case .loaded(let outcome):
            switch outcome {
            case .saved, .unchanged:
                logger.info("DNS policy: \(outcome.logDescription)", privacy: .private)
            case .baseline:
                logger.info("DNS policy: \(outcome.logDescription)", privacy: .public)
            case .refused(let refusal):
                logger.error("DNS policy refused, every query is blocked: \(refusal.logDescription)", privacy: .public)
            }
        case .unreadable:
            logger.error("Stored DNS policy not readable, every query is blocked", privacy: .public)
        }
    }
    
    private static func log(_ result: DNSPolicyLifecycle.ApplyResult) {
        guard let update = result.update else {
            logger.warning("DNS policy not applied: \(result.outcome.logName)", privacy: .public)
            return
        }
        switch update {
        case .unchanged:
            logger.info("DNS policy unchanged", privacy: .public)
        case .saved:
            logger.info("DNS policy updated: \(update.logDescription)", privacy: .private)
        case .resetToBaseline:
            logger.info("DNS policy updated: \(update.logDescription)", privacy: .public)
        case .replayRefused, .refused:
            logger.error("DNS policy update refused: \(update.logDescription)", privacy: .public)
        }
        if result.outcome == .notPersisted {
            logger.error("DNS policy in force but not stored: a restart returns to the stored one", privacy: .public)
        }
    }
}
