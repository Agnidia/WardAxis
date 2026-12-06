//
//  DNSQueryDecider.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisDNS
import WardAxisPolicy

/// What a DNS proxy does with one query once policy has decided.
public enum DNSQueryVerdict: Sendable, Hashable {
    /// Send the query to the resolver it was addressed to. An audit policy or an audit rule
    /// ends here with the denial recorded in the audit buffer.
    case forward(PolicyVerdict)
    /// Answer with ``DNSBlockedResponse/nxdomain(answering:)`` and send nothing upstream.
    case block(PolicyVerdict)
    
    public var policyVerdict: PolicyVerdict {
        switch self {
        case .forward(let verdict), .block(let verdict): verdict
        }
    }
}

/// The one decision call of a DNS proxy provider (ADR 0033 D3).
///
/// Trust boundary: TB10. ``decide(_:application:)`` runs in the provider's flow path for
/// every query: one snapshot read and one rule pass. It does no IPC, no identity lookup and
/// reads no policy from storage: the caller resolves the application first, so this target
/// links no platform code and the tvOS tunnel can reuse it (ADR 0033 D3). Audit-only
/// verdicts go to ``auditBuffer``, which the caller drains off this path (ADR 0024 D4).
///
/// A query is not a connection, so only the application and the host name are known
/// (ADR 0033 D3). Address, transport and port are `.known(nil)`: a rule that names them
/// decides connections in the content filter and does not apply to a lookup, and a rule
/// with an application or host criterion keeps its fail-closed meaning.
public final class DNSQueryDecider: Sendable {
    /// Empty, so every query is blocked, until a policy is published. Use one decider per
    /// provider start, and publish into its store before the provider receives flows.
    public let store: PolicySnapshotStore
    /// Holds the audit-only verdicts of ``store``; the caller drains it off the decision path.
    public let auditBuffer: AuditVerdictBuffer
    
    public init(auditBuffer: AuditVerdictBuffer = AuditVerdictBuffer()) {
        self.auditBuffer = auditBuffer
        store = PolicySnapshotStore(onAuditOnly: { auditBuffer.append($0) })
    }
    
    /// Acts on ``PolicyVerdict/appliedAction``, so it is already `allow` in an audit policy.
    /// A message without a question reads as a host that is `unknown`, so a deny applies.
    ///
    /// `application` is the process that sent the query, resolved by the caller from the
    /// flow's metadata. An application that could not be resolved is ``FlowApplication/unknown``,
    /// never a match.
    public func decide(_ query: DNSMessage, application: FlowApplication) -> DNSQueryVerdict {
        let host: Observed<FlowHost?> = query.question.map { FlowHost.observed(dnsLabels: $0.name.labels) } ?? .unknown
        let flow = PolicyFlow(
            application: application,
            host: host,
            address: .known(nil),
            transport: .known(nil),
            port: .known(nil)
        )
        let verdict = store.decide(flow)
        return switch verdict.appliedAction {
        case .allow: .forward(verdict)
        case .deny: .block(verdict)
        }
    }
}
