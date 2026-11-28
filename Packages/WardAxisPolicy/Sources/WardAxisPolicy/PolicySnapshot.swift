//
//  PolicySnapshot.swift
//
//  Created on 28.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// A validated, immutable policy compiled for the decision path (ADR 0022 D1).
/// Only ``init(compiling:)`` builds one, so a policy built in code is checked too.
public struct PolicySnapshot: Sendable {
    public let identifier: String
    public let revision: Int64
    public let mode: PolicyMode
    public let defaultAction: PolicyAction
    
    /// Enabled rules in the ADR 0021 D1 order. The first that applies is recorded; the
    /// first not in audit that applies is enforced (ADR 0023 D5).
    let orderedRules: [PolicyRule]
    
    /// The sort relies on validation: over unique identifiers the ADR 0021 D1
    /// order is total, so the first rule that applies is the one a full scan picks.
    public init(compiling policy: SecurityPolicy) throws(SchemaError) {
        do {
            try policy.validate()
        } catch {
            throw .invalid(error)
        }
        identifier = policy.identifier
        revision = policy.revision
        mode = policy.mode
        defaultAction = policy.defaultAction
        orderedRules = policy.rules
            .filter(\.enabled)
            .sorted { $0.outranks($1) }
    }
    
    /// Internal, so the store is the only decision path and reports every audit-only verdict
    /// (ADR 0023 D1). One pass: it stops at the first rule not in audit that applies.
    func decide(_ flow: PolicyFlow) -> PolicyVerdict {
        var recorded: PolicyRule?
        var enforced: PolicyRule?
        for rule in orderedRules where rule.applies(to: flow) {
            recorded = recorded ?? rule
            if !rule.audit {
                enforced = rule
                break
            }
        }
        return PolicyVerdict(
            decision: decision(by: recorded),
            enforcedDecision: decision(by: enforced),
            mode: mode,
            policyIdentifier: identifier,
            revision: revision
        )
    }
    
    /// The same decision as ``SecurityPolicy/resolve(_:)``, audit rules included.
    func resolve(_ flow: PolicyFlow) -> PolicyDecision {
        decide(flow).decision
    }
    
    private func decision(by rule: PolicyRule?) -> PolicyDecision {
        rule.map { PolicyDecision(action: $0.action, ruleIdentifier: $0.identifier) }
            ?? PolicyDecision(action: defaultAction, ruleIdentifier: nil)
    }
}
