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

/// Why an answer is replaced with NXDOMAIN.
public enum DNSAnswerBlock: Sendable, Hashable {
    /// Policy denied a CNAME target.
    case policy(PolicyVerdict)
    /// The answer holds more than ``DNSProxyLimits/maximumAliases`` CNAME records. No rule
    /// decided, so there is nothing to record.
    case aliasLimit
}

/// What a DNS proxy does with one answer once policy has decided its aliases.
public enum DNSAnswerVerdict: Sendable, Hashable {
    /// Every alias is allowed, or there is none. An audit policy or rule ends here too.
    case forward
    /// Answer with ``DNSBlockedResponse/nxdomain(answering:)`` instead of the resolver's answer.
    case block(DNSAnswerBlock)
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
        decide(query, application: application, on: store.current)
    }
    
    func decide(_ query: DNSMessage, application: FlowApplication, on snapshot: PolicySnapshot?) -> DNSQueryVerdict {
        let host: Observed<FlowHost?> = query.question.map { FlowHost.observed(dnsLabels: $0.name.labels) } ?? .unknown
        return decide(host: host, application: application, on: snapshot)
    }
    
    /// The decision for one name, as ``decide(_:application:)`` makes it for a question.
    func decide(name: DNSName, application: FlowApplication) -> DNSQueryVerdict {
        decide(name: name, application: application, on: store.current)
    }
    
    func decide(name: DNSName, application: FlowApplication, on snapshot: PolicySnapshot?) -> DNSQueryVerdict {
        decide(host: FlowHost.observed(dnsLabels: name.labels), application: application, on: snapshot)
    }
    
    /// Decides every CNAME target of the answer section for the same application, so an
    /// allowed name cannot resolve through an alias to a denied one (ADR 0035 D5). The first
    /// block wins. DNAME needs no case of its own: a resolver also sends the CNAME it
    /// synthesizes, and for an A or AAAA question the exchange check
    /// (``DNSExchangeCheck``) refuses an answer whose records do not sit on the alias chain,
    /// so a DNAME that rewrites the name without that CNAME cannot reach this decision.
    ///
    /// The CNAME records are counted first. More than ``DNSProxyLimits/maximumAliases``
    /// block with no rule pass and no audit record, because a real chain is a handful of
    /// names and a longer one only spends decisions. The question is not decided again, so
    /// an audit policy records each alias once and the question once.
    ///
    /// This runs on every answer served, cached or not, so a rule change applies at once.
    public func decide(answer: DNSMessage, application: FlowApplication) -> DNSAnswerVerdict {
        decide(answer: answer, application: application, on: store.current)
    }
    
    func decide(answer: DNSMessage, application: FlowApplication, on snapshot: PolicySnapshot?) -> DNSAnswerVerdict {
        let targets = answer.answers.compactMap { record -> DNSName? in
            if case .cname(let target) = record.data {
                target
            } else {
                nil
            }
        }
        guard targets.count <= DNSProxyLimits.maximumAliases else {
            return .block(.aliasLimit)
        }
        for target in targets {
            if case .block(let verdict) = decide(name: target, application: application, on: snapshot) {
                return .block(.policy(verdict))
            }
        }
        return .forward
    }
    
    private func decide(host: Observed<FlowHost?>, application: FlowApplication, on snapshot: PolicySnapshot?) -> DNSQueryVerdict {
        let flow = PolicyFlow(
            application: application,
            host: host,
            address: .known(nil),
            transport: .known(nil),
            port: .known(nil)
        )
        let verdict = store.decide(flow, on: snapshot)
        return switch verdict.appliedAction {
        case .allow: .forward(verdict)
        case .deny: .block(verdict)
        }
    }
}
