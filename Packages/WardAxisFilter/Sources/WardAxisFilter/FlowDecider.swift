//
//  FlowDecider.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisPolicy

/// The one decision call of a content filter provider (ADR 0027 D1).
///
/// Trust boundary: TB10. ``decide(_:)`` runs in the provider's synchronous flow
/// callback: one identity lookup (cached per process), one snapshot read and one
/// rule pass. It does no IPC and reads no policy from storage. Audit-only verdicts
/// go to ``auditBuffer``, which a caller drains off this path (ADR 0024 D4).
public final class FlowDecider: Sendable {
    /// Empty, so every flow is denied, until a policy is published. Use one decider per
    /// filter start, and publish into its store before the filter receives flows.
    public let store: PolicySnapshotStore
    /// Holds the audit-only verdicts of ``store``; the caller drains it off the decision path.
    public let auditBuffer: AuditVerdictBuffer
    private let resolver: AuditTokenIdentityResolver
    
    /// `resolver` turns each flow's audit token into its application; its cache lives as
    /// long as this decider.
    public init(resolver: AuditTokenIdentityResolver, auditBuffer: AuditVerdictBuffer = AuditVerdictBuffer()) {
        self.resolver = resolver
        self.auditBuffer = auditBuffer
        store = PolicySnapshotStore(onAuditOnly: { auditBuffer.append($0) })
    }
    
    /// Apply ``PolicyVerdict/appliedAction``; it is already `allow` in an audit policy.
    public func decide(_ observation: FilterFlowObservation) -> PolicyVerdict {
        let application = observation.isSocketFlow ? resolver.application(auditToken: observation.auditToken) : .unknown
        return store.decide(observation.policyFlow(application: application))
    }
}
