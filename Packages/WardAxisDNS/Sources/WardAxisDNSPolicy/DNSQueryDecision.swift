//
//  DNSQueryDecision.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import WardAxisDNS
import WardAxisPolicy

/// One query's policy: the decider, its snapshot and the sending application, fixed on arrival.
///
/// The question and its answer's aliases are decided on that one snapshot, so a policy update
/// between them cannot split the decision across revisions (ADR 0035 D5). If the decider is
/// replaced meanwhile, ``isCurrent`` turns `false` and the caller fails closed.
public struct DNSQueryDecision: Sendable {
    private let decider: DNSQueryDecider
    private let snapshot: PolicySnapshot?
    private let current: @Sendable () -> Bool
    public let application: FlowApplication
    
    public init(decider: DNSQueryDecider, application: FlowApplication) {
        self.init(decider: decider, application: application, isCurrent: { true })
    }
    
    init(decider: DNSQueryDecider, application: FlowApplication, isCurrent: @escaping @Sendable () -> Bool) {
        self.decider = decider
        snapshot = decider.store.current
        self.application = application
        current = isCurrent
    }
    
    /// Where this query may go, from the snapshot that decided it, so the rules and the resolver
    /// are one revision. An audit policy records and never changes traffic (ADR 0023), so the
    /// resolver of one is not applied.
    public var upstreamChoice: DNSUpstreamChoice {
        guard let snapshot else {
            return .none
        }
        guard snapshot.mode != .audit, let resolvers = snapshot.dnsResolvers else {
            return .addressed
        }
        // Validation refuses an empty list. One that got through anyway stays `.configured`, so
        // the relays drop its queries: the app's own resolver must not stand in for the policy's.
        return .configured(resolvers)
    }
    
    /// `false` once the lifecycle that made this decision has replaced its decider or stopped.
    public var isCurrent: Bool {
        current()
    }
    
    public func decide(_ query: DNSMessage) -> DNSQueryVerdict {
        decider.decide(query, application: application, on: snapshot)
    }
    
    public func decide(answer: DNSMessage) -> DNSAnswerVerdict {
        decider.decide(answer: answer, application: application, on: snapshot)
    }
}
