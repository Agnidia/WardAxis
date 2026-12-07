//
//  DNSProxyProvider.swift
//
//  Created on 25.11.2026.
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

/// A DNS proxy that enforces the domain policy: each query goes to the resolver it was
/// addressed to, unless the policy denies its name (ADR 0033).
///
/// Trust boundary: TB10, every DNS query on the Mac once the proxy runs. Every message is
/// parsed with `WardAxisDNS`, and one that does not parse, or a response that does not answer
/// its query, is dropped. A query that parses is decided by ``DNSPolicyLifecycle`` on the
/// name, as the system reports it, and the process that sent it; a denied one is answered
/// with NXDOMAIN and never leaves the Mac. The provider chooses no upstream. It keeps resolver
/// answers in memory only, bounded in count, size and age, and drops them at stop (ADR 0035).
/// Fail closed: a flow that is not UDP or TCP, and a flow over the cap, is accepted and then
/// closed. Returning `false` would hand the decision back to the system, so the provider
/// closes the flow itself. A configuration that cannot be read, and a document that is
/// refused, deny every query.
///
/// The policy comes from the saved configuration at start and on every change of it, or the
/// audit baseline when none is saved (ADR 0033 D6). Each provider object owns its own policy
/// lifecycle, identity cache and start task, so nothing outlives a stop (ADR 0030 D2).
///
/// The log carries counters and the fixed name of a drop reason only: never a domain
/// name, an address, or a byte of a message.
final class DNSProxyProvider: NEDNSProxyProvider {
    private static let logger = Log(category: .dns)
    
    private let flows = DNSFlowRegistry(limit: DNSProxyLimits.maximumConcurrentFlows)
    private let budget = DNSExchangeBudget()
    private let answers = DNSResolverAnswers()
    private let statistics = DNSProxyStatistics()
    private let policy: DNSPolicyGate
    private let drain = DNSAuditDrain()
    private let session: DNSProxySession
    
    override init() {
        let lifecycle = DNSPolicyLifecycle()
        policy = DNSPolicyGate(lifecycle: lifecycle, identities: .live())
        session = DNSProxySession(
            policy: lifecycle,
            reader: DNSPolicyConfigurationReader(),
            statistics: statistics,
            flows: flows,
            drain: drain
        )
        super.init()
    }
    
    override func startProxy(options _: [String: Any]? = nil, completionHandler: @escaping @Sendable (Error?) -> Void) {
        // A stop closed the cache; this session starts with it open and empty.
        answers.reopen()
        session.start(completionHandler: completionHandler)
    }
    
    override func stopProxy(with _: NEProviderStopReason) async {
        // The start task first: it may still be reading the configuration, and the lifecycle,
        // the timer and the flows it would install must not outlive this stop.
        await session.stop()
        drain.stop()
        if let stopped = policy.lifecycle.stop() {
            DNSAuditDrain.report(stopped.drain())
        }
        flows.closeAll()
        answers.removeAll()
        Self.logger.info("DNS proxy stopped: \(statistics.summary)", privacy: .public)
    }
    
    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        switch flow {
        case let udp as NEAppProxyUDPFlow:
            admit(DNSUDPFlowRelay(flow: udp, statistics: statistics, budget: budget, answers: answers, policy: policy), refusing: udp)
        case let tcp as NEAppProxyTCPFlow:
            admit(DNSTCPFlowRelay(flow: tcp, statistics: statistics, budget: budget, answers: answers, policy: policy), refusing: tcp)
        default:
            refuse(flow)
        }
        return true
    }
    
    // MARK: - Private
    
    /// The provider retains the flow once it returns `true`, so every path ends with the
    /// flow either running or closed.
    private func admit(_ relay: some DNSFlowRelay, refusing flow: NEAppProxyFlow) {
        guard flows.admit({ await relay.run() }) else {
            refuse(flow)
            return
        }
        statistics.count(.flowsAccepted)
    }
    
    private func refuse(_ flow: NEAppProxyFlow) {
        statistics.count(.flowsRefused)
        let refusal = NSError(domain: NEAppProxyErrorDomain, code: NEAppProxyFlowError.refused.rawValue)
        flow.closeReadWithError(refusal)
        flow.closeWriteWithError(refusal)
    }
}

/// Drains the audit-only verdicts off the decision path, on a timer of its own. Sendable, so
/// the start task can arm it without touching the provider.
final class DNSAuditDrain: Sendable {
    private static let logger = Log(category: .dns)
    private static let interval: DispatchTimeInterval = .seconds(10)
    
    private let queue = DispatchQueue(label: "dnsproxy.audit-drain", qos: .utility)
    private let timer = Mutex<DispatchSourceTimer?>(nil)
    
    func start(_ buffer: AuditVerdictBuffer) {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
        source.setEventHandler { Self.report(buffer.drain()) }
        source.resume()
        timer.withLock { current in
            current?.cancel()
            current = source
        }
    }
    
    func stop() {
        timer.withLock { current in
            current?.cancel()
            current = nil
        }
    }
    
    /// Identifiers only; issuer-chosen rule and policy names keep the lines `.private` (ADR 0024 D3).
    static func report(_ drain: AuditVerdictBuffer.Drain) {
        for verdict in drain.verdicts {
            logger.info("Audit-only verdict: \(verdict.logDescription)", privacy: .private)
        }
        if drain.dropped > 0 {
            logger.warning("Audit-only verdicts dropped: \(drain.dropped)", privacy: .public)
        }
    }
}
