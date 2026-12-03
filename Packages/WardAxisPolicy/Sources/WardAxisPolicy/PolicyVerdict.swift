//
//  PolicyVerdict.swift
//
//  Created on 28.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// The only public decision output, from ``PolicySnapshotStore/decide(_:)``, so a
/// provider cannot apply a decision and skip audit (ADR 0023 D1). Holds no flow field.
public struct PolicyVerdict: Sendable, Hashable {
    /// What every enabled rule decides, audit rules included: the decision to record (D2).
    public let decision: PolicyDecision
    
    /// What the rules not in audit decide. Equal to ``decision`` unless an audit rule won.
    public let enforcedDecision: PolicyDecision
    
    /// `.enforce` when no snapshot was active, so audit never applies without a valid policy (D3).
    public let mode: PolicyMode
    
    /// The snapshot that decided, fixed when the verdict is built, so a report made after a
    /// newer publish still names its own policy. `nil` only for the no-snapshot deny (D2, D3).
    public let policyIdentifier: String?
    public let revision: Int64?
    
    /// Internal, so every verdict comes from a validated snapshot or the no-snapshot deny.
    init(decision: PolicyDecision, enforcedDecision: PolicyDecision, mode: PolicyMode, policyIdentifier: String?, revision: Int64?) {
        self.decision = decision
        self.enforcedDecision = enforcedDecision
        self.mode = mode
        self.policyIdentifier = policyIdentifier
        self.revision = revision
    }
    
    /// An audit policy allows every flow, and an audit rule never changes this value (D1, D5).
    public var appliedAction: PolicyAction {
        switch mode {
        case .enforce: enforcedDecision.action
        case .audit: .allow
        }
    }
    
    /// Audit changed the outcome: the recorded or the enforce-mode action is not the
    /// applied one. Both are checked, as an audit rule can hide the deny of an audit policy (D2).
    public var isAuditOnly: Bool {
        decision.action != appliedAction || enforcedDecision.action != appliedAction
    }
    
    /// `nil` only for the no-snapshot deny.
    public var policy: PolicyReference? {
        guard let policyIdentifier, let revision else {
            return nil
        }
        return PolicyReference(identifier: policyIdentifier, revision: revision)
    }
    
    /// The recorded decision as an event carries it, with the enforced decision whenever an
    /// audit rule changed it, so the rule or default that set the applied action is always named (ADR 0024 D2).
    public var explanation: DecisionExplanation {
        DecisionExplanation(
            action: decision.action,
            reason: decision.reason,
            ruleIdentifier: decision.ruleIdentifier,
            policy: policy,
            mode: mode,
            audit: isAuditOnly,
            enforced: enforcedDecision == decision ? nil : EnforcedDecision(enforcedDecision)
        )
    }
    
    /// The flow part of a `flowDecision` event. The provider supplies the flow fields,
    /// as a verdict holds none (ADR 0023 D2).
    public func flowSummary(remoteHost: String, remotePort: Int, transport: TransportProtocol) -> FlowSummary {
        FlowSummary(remoteHost: remoteHost, remotePort: remotePort, transport: transport, action: appliedAction, decision: explanation)
    }
    
    /// No flow field; log it as `.private`, as its identifiers are issuer-chosen (ADR 0024 D3).
    public var logDescription: String {
        explanation.logDescription(appliedAction: appliedAction)
    }
}

extension EnforcedDecision {
    init(_ decision: PolicyDecision) {
        self.init(action: decision.action, reason: decision.reason, ruleIdentifier: decision.ruleIdentifier)
    }
}
