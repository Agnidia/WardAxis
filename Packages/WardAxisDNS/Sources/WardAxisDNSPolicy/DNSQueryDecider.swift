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
    /// Send the query to the resolvers ``DNSQueryDecision/upstreamChoice`` names: the ones the
    /// policy configures, in order, else the one the query was addressed to. An audit policy or an audit
    /// rule ends here with the denial recorded in the audit buffer.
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
/// Trust boundary: TB10. One snapshot read and one rule pass per decision, with no IPC or
/// storage read; the caller resolves the application (ADR 0033 D3). Audit verdicts go to
/// ``auditBuffer`` (ADR 0024 D4). A query is not a connection, so address, transport and port
/// are `.known(nil)`: rules that name them never match a lookup.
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
    
    /// Acts on ``PolicyVerdict/appliedAction``, so an audit policy already reads `allow`. A
    /// message without a question reads as an `unknown` host. An unresolved `application` is
    /// ``FlowApplication/unknown``, which never matches.
    public func decide(_ query: DNSMessage, application: FlowApplication) -> DNSQueryVerdict {
        decide(query, application: application, on: store.current)
    }
    
    func decide(_ query: DNSMessage, application: FlowApplication, on snapshot: PolicySnapshot?) -> DNSQueryVerdict {
        let host: Observed<FlowHost?> = query.question.map { FlowHost.observed(dnsLabels: $0.name.labels) } ?? .unknown
        return decide(host: host, application: application, on: snapshot)
    }
    
    func decide(name: DNSName, application: FlowApplication) -> DNSQueryVerdict {
        decide(name: name, application: application, on: store.current)
    }
    
    func decide(name: DNSName, application: FlowApplication, on snapshot: PolicySnapshot?) -> DNSQueryVerdict {
        decide(host: FlowHost.observed(dnsLabels: name.labels), application: application, on: snapshot)
    }
    
    /// Decides every CNAME target of the answer, so an allowed name cannot reach a denied one
    /// through an alias (ADR 0035 D5). The first block wins. More than
    /// ``DNSProxyLimits/maximumAliases`` CNAMEs block without a rule pass.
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
