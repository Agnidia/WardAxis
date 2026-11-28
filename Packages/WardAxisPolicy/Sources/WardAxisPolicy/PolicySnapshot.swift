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

    /// Enabled rules in the ADR 0021 D1 order: the first that applies wins.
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

    /// The same decision as ``SecurityPolicy/resolve(_:)``. ``mode`` is not read (NET-014).
    public func resolve(_ flow: PolicyFlow) -> PolicyDecision {
        guard let winner = orderedRules.first(where: { $0.applies(to: flow) }) else {
            return PolicyDecision(action: defaultAction, ruleIdentifier: nil)
        }
        return PolicyDecision(action: winner.action, ruleIdentifier: winner.identifier)
    }
}
