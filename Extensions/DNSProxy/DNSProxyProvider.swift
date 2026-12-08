//
//  DNSProxyProvider.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisFilter
import WardAxisPolicy
import WardAxisTelemetry

/// A DNS proxy that enforces the domain policy: each query goes to the resolver the policy
/// names, or else the one it was addressed to, unless the policy denies its name (ADR 0033).
///
/// Trust boundary: TB10, every DNS query on the Mac. A message that does not parse, or a
/// response that does not answer its query, is dropped. A denied query is answered with
/// NXDOMAIN and never leaves the Mac. A configured resolver is never replaced by the
/// addressed one, and the provider keeps resolver answers in memory only, bounded and cleared
/// at stop (ADR 0035). Fail closed: a flow that is neither UDP nor TCP, or one over the cap,
/// is closed here, because `false` would hand it back to the system. An unreadable stored policy
/// or a refused document denies every query.
///
/// The policy is the last document the app sent and the provider stored, or the audit baseline
/// when it has none (ADR 0033 D6b). Logs carry counters and fixed reason names only, never a name
/// or address.
final class DNSProxyProvider: NEDNSProxyProvider {
    private static let logger = Log(category: .dns)
    
    /// The one dependency handed over from `main.swift`: the system creates the provider with
    /// `init()` and takes none (ADR 0030 D2). Write-once, so nothing can swap the inbox that
    /// the policy listener serves.
    private static let injectedHandover = WriteOnceSlot<DNSProxyHandover>()
    
    private let flows = DNSFlowRegistry(limit: DNSProxyLimits.maximumConcurrentFlows)
    private let budget = DNSExchangeBudget()
    private let answers = DNSResolverAnswers()
    private let statistics = DNSProxyStatistics()
    private let policy: DNSPolicyGate
    private let drain = AuditVerdictDrain(label: "dnsproxy.audit-drain", logger: DNSProxyProvider.logger)
    private let session: DNSProxySession
    
    override init() {
        let lifecycle = DNSPolicyLifecycle()
        let handover = Self.handover()
        policy = DNSPolicyGate(lifecycle: lifecycle, identities: .live())
        session = DNSProxySession(
            policy: lifecycle,
            store: handover.store,
            statistics: statistics,
            flows: flows,
            drain: drain,
            inbox: handover.inbox
        )
        super.init()
    }
    
    /// Called once from `main.swift`, before the system creates a provider. Later calls do nothing.
    static func inject(_ handover: DNSProxyHandover) {
        injectedHandover.set(handover)
    }
    
    override func startProxy(options _: [String: Any]? = nil, completionHandler: @escaping @Sendable (Error?) -> Void) {
        // A stop closed the cache; this session starts with it open and empty.
        answers.reopen()
        session.start(completionHandler: completionHandler)
    }
    
    override func stopProxy(with _: NEProviderStopReason) async {
        // The session first: no document may be applied once the lifecycle, the timer and the
        // flows below are gone.
        session.stop()
        drain.stop()
        if let stopped = policy.lifecycle.stop() {
            drain.report(stopped.drain())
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
    
    /// Without the handoff the provider has no store location and a listener nobody serves, so it
    /// blocks every query (an unreadable store) until the app is fixed: a missing wire is a defect,
    /// never an open resolver.
    private static func handover() -> DNSProxyHandover {
        if let handover = injectedHandover.value {
            return handover
        }
        logger.error("Policy handover not injected: the policy is not served", privacy: .public)
        return DNSProxyHandover(inbox: DNSPolicyInbox(), store: DNSPolicyStore(fileURL: nil))
    }
    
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

/// What lives as long as the extension process and reaches each provider: the inbox the policy
/// listener serves and the store of the last accepted policy (ADR 0033 D6b).
struct DNSProxyHandover: Sendable {
    let inbox: DNSPolicyInbox
    let store: DNSPolicyStore
}
