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
import WardAxisPolicy
import WardAxisTelemetry

/// One start of the provider, and the one task that owns it (ADR 0033 D6, D7).
///
/// Trust boundary: TB4, the saved configuration. The task subscribes to change
/// notifications, reads the configuration, and only then installs the policy and opens the
/// flows, so no change falls between the read and the first update, and no flow meets a
/// provider whose policy is not in place. ``stop()`` cancels the task and waits for it,
/// so a stop that arrives during the start read leaves nothing running: the policy is not
/// installed, no flow opens, no timer arms.
///
/// Fail closed: a configuration that cannot be read at start denies every query. The task
/// then reads again after 1, 2, 4, 8, 16 and then every 30 seconds (``DNSReloadBackoff``)
/// and starts normally on the first success. A read that fails on a change leaves the
/// policy in force, which was already validated.
///
/// The log carries fixed strings; the policy outcomes are `.private` when they hold an
/// issuer-chosen identifier.
final class DNSProxySession: Sendable {
    private static let logger = Log(category: .dns)
    
    private let policy: DNSPolicyLifecycle
    private let reader: DNSPolicyConfigurationReader
    private let statistics: DNSProxyStatistics
    private let flows: DNSFlowRegistry
    private let drain: DNSAuditDrain
    private let task = Mutex<Task<Void, Never>?>(nil)
    
    init(
        policy: DNSPolicyLifecycle,
        reader: DNSPolicyConfigurationReader,
        statistics: DNSProxyStatistics,
        flows: DNSFlowRegistry,
        drain: DNSAuditDrain
    ) {
        self.policy = policy
        self.reader = reader
        self.statistics = statistics
        self.flows = flows
        self.drain = drain
    }
    
    /// The system calls `completionHandler` once, and the provider takes no flow before it.
    func start(completionHandler: @escaping @Sendable (Error?) -> Void) {
        let owned = Task { await run(completionHandler: completionHandler) }
        task.withLock { $0 = owned }
    }
    
    /// Returns when the task has ended. Call before the lifecycle, the drain and the flows are stopped.
    func stop() async {
        let owned = task.withLock { current in
            defer { current = nil }
            return current
        }
        owned?.cancel()
        await owned?.value
    }
    
    // MARK: - Task
    
    private func run(completionHandler: @escaping @Sendable (Error?) -> Void) async {
        // A one-slot buffer: a burst of notifications is one reload, and nothing queues without bound.
        let (wakes, trigger) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        // Registered before the start reads, so no change falls between them; an update that
        // repeats the start policy is `unchanged`.
        let observer = NotificationCenter.default.addObserver(forName: .NEDNSProxyConfigurationDidChange, object: nil, queue: nil) { [reader, statistics] _ in
            if reader.isExternalChange() {
                trigger.yield()
            } else {
                statistics.count(.changesSuppressed)
            }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            trigger.finish()
        }
        let document = await reader.read()
        guard !Task.isCancelled else {
            completionHandler(CancellationError())
            return
        }
        install(document)
        completionHandler(nil)
        await reload(on: wakes, retrying: trigger, startedUnreadable: document == nil)
    }
    
    /// Publishes the start policy, then opens the flows and arms the drain.
    private func install(_ document: ProviderPolicyDocument?) {
        if let document {
            Self.log(policy.start(document))
        } else {
            policy.startDenyingAll()
            Self.logger.error("DNS policy configuration not readable, every query is blocked", privacy: .public)
        }
        flows.open()
        if let buffer = policy.auditBuffer {
            drain.start(buffer)
        }
        Self.logger.info("DNS proxy started", privacy: .public)
    }
    
    /// One reload at a time, in arrival order: the stream is the queue, and a retry is only
    /// another entry in it. Ends when the task is cancelled.
    private func reload(on wakes: AsyncStream<Void>, retrying trigger: AsyncStream<Void>.Continuation, startedUnreadable: Bool) async {
        var unreadable = startedUnreadable
        var backoff = DNSReloadBackoff()
        var retry: Task<Void, Never>?
        defer { retry?.cancel() }
        
        func scheduleRetry() {
            retry?.cancel()
            let delay = backoff.nextDelay()
            retry = Task {
                try? await Task.sleep(for: delay)
                if !Task.isCancelled {
                    trigger.yield()
                }
            }
        }
        
        if unreadable {
            scheduleRetry()
        }
        for await _ in wakes {
            statistics.count(.reloads)
            if unreadable {
                statistics.count(.reloadRetries)
            }
            let document = await reader.read()
            guard !Task.isCancelled else { return }
            guard let document else {
                statistics.count(.reloadFailures)
                if statistics.firstSighting(of: "reloadUnreadable") {
                    Self.logger.warning("DNS policy configuration not readable, the policy in force stays", privacy: .public)
                }
                if unreadable {
                    scheduleRetry()
                }
                continue
            }
            if unreadable {
                unreadable = false
                backoff.reset()
                retry?.cancel()
                retry = nil
                Self.logger.info("DNS policy configuration readable again", privacy: .public)
            }
            Self.log(policy.update(document))
        }
    }
    
    // MARK: - Log
    
    private static func log(_ outcome: ProviderPolicyLoader.Outcome) {
        switch outcome {
        case .saved, .unchanged:
            logger.info("DNS policy: \(outcome.logDescription)", privacy: .private)
        case .baseline:
            logger.info("DNS policy: \(outcome.logDescription)", privacy: .public)
        case .refused(let refusal):
            logger.error("DNS policy refused, every query is blocked: \(refusal.logDescription)", privacy: .public)
        }
    }
    
    /// `nil` is a change seen after a stop, and `unchanged` the same policy saved again: neither is logged.
    private static func log(_ outcome: ProviderPolicyLoader.UpdateOutcome?) {
        guard let outcome else { return }
        switch outcome {
        case .unchanged:
            break
        case .saved:
            logger.info("DNS policy updated: \(outcome.logDescription)", privacy: .private)
        case .resetToBaseline:
            logger.info("DNS policy updated: \(outcome.logDescription)", privacy: .public)
        case .replayRefused, .refused:
            logger.error("DNS policy update refused: \(outcome.logDescription)", privacy: .public)
        }
    }
}
