//
//  DecisionExplanation.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Why a policy decided as it did (ADR 0024 D1). A closed set, so an event never
/// carries free text and every reader renders the same reason.
public enum DecisionReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// Every criterion of the deciding rule matched a known field.
    case ruleMatched
    
    /// A deny rule applied because a field it names was unknown (ADR 0016 D3).
    case ruleUnknownField
    
    /// No rule applied, so the policy's default action decided.
    case defaultAction
    
    /// No valid policy was active, so the component denied (ADR 0022 D4).
    case noActivePolicy
    
    /// The reasons that a rule decided; only these name a rule.
    public var namesRule: Bool {
        switch self {
        case .ruleMatched, .ruleUnknownField: true
        case .defaultAction, .noActivePolicy: false
        }
    }
}

/// The recorded decision for one flow, with what decided it (ADR 0024 D2).
///
/// Holds an action, a reason and identifiers only: no host, address, port or
/// application, so rendering it never renders flow content.
public struct DecisionExplanation: Sendable, Hashable, Codable {
    /// What every enabled rule decides, audit rules included (ADR 0023 D2).
    /// Differs from ``FlowSummary/action`` only when ``audit`` is set.
    public let action: PolicyAction
    
    public let reason: DecisionReason
    
    /// Set if and only if ``DecisionReason/namesRule``.
    public let ruleIdentifier: String?
    
    /// The policy that decided; `nil` if and only if ``DecisionReason/noActivePolicy``.
    public let policy: PolicyReference?
    
    /// The mode of the policy that decided; `.enforce` under ``DecisionReason/noActivePolicy``.
    /// Only an audit policy lets the applied action differ from the enforced one, so
    /// validation needs it to refuse an enforce-mode deny reported as allowed.
    public let mode: PolicyMode
    
    /// Audit changed the outcome (ADR 0023 D2): the recorded or the enforced action
    /// is not the applied one.
    public let audit: Bool
    
    /// What the rules not in audit decide, present if and only if it differs from the
    /// recorded decision. When an audit rule wins, this names the rule or default that
    /// set the applied action, so the event never hides it behind the trial rule.
    public let enforced: EnforcedDecision?
    
    public init(
        action: PolicyAction,
        reason: DecisionReason,
        ruleIdentifier: String?,
        policy: PolicyReference?,
        mode: PolicyMode,
        audit: Bool,
        enforced: EnforcedDecision? = nil
    ) {
        self.action = action
        self.reason = reason
        self.ruleIdentifier = ruleIdentifier
        self.policy = policy
        self.mode = mode
        self.audit = audit
        self.enforced = enforced
    }
    
    /// Fixed keys, enum values and validated identifiers only, never a flow field (ADR 0024 D3).
    /// The identifiers are issuer-chosen, so callers log the line as `.private`.
    public func logDescription(appliedAction: PolicyAction) -> String {
        var parts = ["applied=\(appliedAction.rawValue)", "decision=\(action.rawValue)", "reason=\(reason.rawValue)"]
        if let ruleIdentifier {
            parts.append("rule=\(ruleIdentifier)")
        }
        if let policy {
            parts.append("policy=\(policy.identifier)")
            parts.append("revision=\(policy.revision)")
        }
        parts.append("mode=\(mode.rawValue)")
        parts.append("audit=\(audit)")
        if let enforced {
            parts.append("enforced=\(enforced.action.rawValue)")
            parts.append("enforcedReason=\(enforced.reason.rawValue)")
            if let rule = enforced.ruleIdentifier {
                parts.append("enforcedRule=\(rule)")
            }
        }
        return parts.joined(separator: " ")
    }
    
    /// Refuses an explanation that names a rule or a policy that cannot have decided,
    /// so an event never credits a decision to the wrong source.
    func validate(at path: String, appliedAction: PolicyAction) throws(SchemaViolation) {
        let enforcedAction = enforced?.action ?? action
        if audit {
            // Audit must have changed the outcome, or the flag credits the decision to audit falsely.
            guard action != appliedAction || enforcedAction != appliedAction else {
                throw SchemaViolation(at: path, CodingKeys.audit, reason: .contradictory)
            }
        } else {
            guard action == appliedAction else {
                throw SchemaViolation(at: path, CodingKeys.action, reason: .contradictory)
            }
            guard enforcedAction == appliedAction else {
                throw SchemaViolation(at: SchemaPath.member(path, CodingKeys.enforced), CodingKeys.action, reason: .contradictory)
            }
        }
        // An enforce-mode policy applies what its enforced rules decide; only an audit policy
        // allows a flow they deny (ADR 0023 D1), so the mode decides which action may apply.
        guard appliedAction == (mode == .audit ? .allow : enforcedAction) else {
            throw SchemaViolation(at: path, CodingKeys.mode, reason: .contradictory)
        }
        try Self.validateCredit(action: action, reason: reason, ruleIdentifier: ruleIdentifier, at: path)
        switch (reason, policy) {
        case (.noActivePolicy, .some):
            throw SchemaViolation(at: path, CodingKeys.policy, reason: .contradictory)
        case (.noActivePolicy, nil):
            // No policy means no audit mode and no rules: audit needs a valid snapshot (ADR 0023 D3).
            guard !audit, action == .deny else {
                throw SchemaViolation(at: path, audit ? CodingKeys.audit : CodingKeys.action, reason: .contradictory)
            }
            guard mode == .enforce else {
                throw SchemaViolation(at: path, CodingKeys.mode, reason: .contradictory)
            }
            guard enforced == nil else {
                throw SchemaViolation(at: path, CodingKeys.enforced, reason: .contradictory)
            }
        case (_, nil):
            throw SchemaViolation(at: path, CodingKeys.policy, reason: .missingRequired)
        case (_, .some(let policy)):
            try policy.validate(at: SchemaPath.member(path, CodingKeys.policy))
        }
        if let enforced {
            let enforcedPath = SchemaPath.member(path, CodingKeys.enforced)
            // An enforced part equal to the recorded decision adds nothing and could only mislead.
            // A recorded default means no rule applied, audit or not, so none was enforced either;
            // and one rule is either in audit or not, so it cannot be both recorded and enforced.
            guard enforced.reason != .noActivePolicy,
                  enforced != recorded,
                  reason != .defaultAction,
                  ruleIdentifier == nil || enforced.ruleIdentifier != ruleIdentifier
            else {
                throw SchemaViolation(path: enforcedPath, reason: .contradictory)
            }
            try Self.validateCredit(action: enforced.action, reason: enforced.reason, ruleIdentifier: enforced.ruleIdentifier, at: enforcedPath)
        }
    }
    
    /// The recorded decision in the enforced part's shape, to compare the two.
    var recorded: EnforcedDecision {
        EnforcedDecision(action: action, reason: reason, ruleIdentifier: ruleIdentifier)
    }
    
    /// A rule reason names a rule and other reasons name none; an unknown field lets
    /// only a deny rule apply (ADR 0016 D3), so an allow with that reason is forged.
    private static func validateCredit(action: PolicyAction, reason: DecisionReason, ruleIdentifier: String?, at path: String) throws(SchemaViolation) {
        guard reason != .ruleUnknownField || action == .deny else {
            throw SchemaViolation(at: path, CodingKeys.action, reason: .contradictory)
        }
        switch (reason.namesRule, ruleIdentifier) {
        case (true, nil):
            throw SchemaViolation(at: path, CodingKeys.ruleIdentifier, reason: .missingRequired)
        case (false, .some):
            throw SchemaViolation(at: path, CodingKeys.ruleIdentifier, reason: .contradictory)
        case (true, .some(let identifier)):
            try FieldRules.requireIdentifier(identifier, at: path, CodingKeys.ruleIdentifier)
        case (false, nil):
            break
        }
    }
}

/// The decision of the rules not in audit, when an audit rule changed the recorded one
/// (ADR 0024 D2). Never ``DecisionReason/noActivePolicy``: it exists only under a policy.
public struct EnforcedDecision: Sendable, Hashable, Codable {
    public let action: PolicyAction
    public let reason: DecisionReason
    
    /// Set if and only if ``DecisionReason/namesRule``.
    public let ruleIdentifier: String?
    
    public init(action: PolicyAction, reason: DecisionReason, ruleIdentifier: String?) {
        self.action = action
        self.reason = reason
        self.ruleIdentifier = ruleIdentifier
    }
}
