//
//  DNSQueryDecision.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import WardAxisDNS
import WardAxisPolicy

/// One query's policy: the decider active when the query arrived, the policy snapshot it held
/// then, and the application that sent it, resolved once.
///
/// The question and the aliases of its answer are decided on that one snapshot, so a policy
/// update between the two cannot make a query pass on one revision and its answer on another
/// (ADR 0035 D5). The snapshot is immutable; the store keeps publishing into the same decider.
///
/// A decider that is replaced while an answer is pending (a refused or reset policy, or a
/// stop) is the proxy denying everything, and the answer must not outlive that: ``isCurrent``
/// goes `false`, and the caller fails closed.
public struct DNSQueryDecision: Sendable {
    private let decider: DNSQueryDecider
    private let snapshot: PolicySnapshot?
    private let current: @Sendable () -> Bool
    public let application: FlowApplication
    
    /// A decision that stays current for as long as the caller holds it.
    public init(decider: DNSQueryDecider, application: FlowApplication) {
        self.init(decider: decider, application: application, isCurrent: { true })
    }
    
    init(decider: DNSQueryDecider, application: FlowApplication, isCurrent: @escaping @Sendable () -> Bool) {
        self.decider = decider
        snapshot = decider.store.current
        self.application = application
        current = isCurrent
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
