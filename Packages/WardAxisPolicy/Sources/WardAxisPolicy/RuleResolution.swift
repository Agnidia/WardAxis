//
//  RuleResolution.swift
//
//  Created on 28.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// Every field of one flow that a rule criterion can name, each as the
/// provider observed it. A provider that cannot supply a field passes
/// `unknown`, and each criterion fails closed by action (ADR 0016 D3).
public struct PolicyFlow: Sendable, Hashable {
    public let application: FlowApplication
    public let host: Observed<FlowHost?>
    public let address: Observed<FlowAddress?>
    public let transport: Observed<TransportProtocol?>
    public let port: Observed<FlowPort?>
    
    public init(
        application: FlowApplication = .unknown,
        host: Observed<FlowHost?> = .unknown,
        address: Observed<FlowAddress?> = .unknown,
        transport: Observed<TransportProtocol?> = .unknown,
        port: Observed<FlowPort?> = .unknown
    ) {
        self.application = application
        self.host = host
        self.address = address
        self.transport = transport
        self.port = port
    }
}

/// What a policy decides for one flow; read it from ``PolicyVerdict``.
public struct PolicyDecision: Sendable, Hashable {
    public let action: PolicyAction
    
    /// Why ``action`` was decided (ADR 0024 D1); a rule reason if and only if ``ruleIdentifier`` is set.
    public let reason: DecisionReason
    
    /// The rule that decided, or `nil` when ``SecurityPolicy/defaultAction`` decided
    /// or no policy was active (``PolicyVerdict/revision`` is `nil` then).
    public let ruleIdentifier: String?
    
    public init(action: PolicyAction, reason: DecisionReason, ruleIdentifier: String?) {
        self.action = action
        self.reason = reason
        self.ruleIdentifier = ruleIdentifier
    }
    
    static let noActivePolicy = PolicyDecision(action: .deny, reason: .noActivePolicy, ruleIdentifier: nil)
}

/// How narrow a rule is, independent of any flow, so two rules always resolve
/// the same way (ADR 0021 D2). A greater value is more specific.
///
/// An absent criterion takes the broadest value of its component, and an entry
/// that bypassed validation or an empty list the broadest value a present one
/// can have. Every rule therefore has a value in every component, and the
/// order is total: a partial order would let the scan order pick the winner (R6).
struct RuleSpecificity: Sendable, Hashable, Comparable {
    /// Named criteria that narrow the match; a bundle identifier counts as one
    /// more. A criterion at the broadest value of its component counts as none,
    /// so a criterion that excludes nothing cannot outrank a narrower rule.
    let criteriaCount: Int
    
    /// 0 when absent, 1 when an entry bypassed validation, `1 + labels` for the
    /// broadest wildcard, ``exactHostRank`` when every entry is an exact name.
    let hostRank: Int
    
    /// Address bits after the prefix of the broadest network; fewer is narrower.
    let networkHostBits: Int
    
    /// Ports the ranges cover together, overlaps counted once; fewer is narrower.
    let portCount: Int
    
    /// Above any wildcard: a host name has at most 127 labels.
    static let exactHostRank = 256
    
    private static let bypassedHostRank = 1
    private static let broadestNetworkHostBits = SchemaLimits.ipv6Bits
    private static let absentNetworkHostBits = broadestNetworkHostBits + 1
    private static let maximumPortCount = SchemaLimits.validPorts.count
    private static let absentPortCount = maximumPortCount + 1
    
    init(
        application: ApplicationMatcher?,
        hosts: CompiledHosts?,
        networks: [IPNetwork?]?,
        transport: TransportProtocol?,
        ports: [PortRange]?
    ) {
        hostRank = hosts.map(Self.hostRank) ?? 0
        networkHostBits = networks.map(Self.networkHostBits) ?? Self.absentNetworkHostBits
        portCount = ports.map(Self.portCount) ?? Self.absentPortCount
        criteriaCount = [
            application != nil,
            application?.bundleIdentifier != nil,
            hosts != nil && hostRank != Self.bypassedHostRank,
            networks.map { !Self.coversEveryAddress($0) } ?? false,
            transport != nil,
            ports != nil && portCount != Self.maximumPortCount
        ].count(where: \.self)
    }
    
    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.criteriaCount, lhs.hostRank, -lhs.networkHostBits, -lhs.portCount)
            < (rhs.criteriaCount, rhs.hostRank, -rhs.networkHostBits, -rhs.portCount)
    }
    
    private static func hostRank(_ hosts: CompiledHosts) -> Int {
        guard !hosts.hasInvalid, !hosts.patterns.isEmpty else {
            return bypassedHostRank
        }
        // `*.example.test` keeps two labels after the wildcard: the dots count them.
        let wildcardRanks = hosts.patterns.lazy
            .filter { $0.hasPrefix("*.") }
            .map { 1 + $0.utf8.count(where: { $0 == UInt8(ascii: ".") }) }
        return wildcardRanks.min() ?? exactHostRank
    }
    
    private static func networkHostBits(_ networks: [IPNetwork?]) -> Int {
        // An entry that bypassed validation could cover anything, so it ranks as `/0` IPv6.
        networks.map { $0?.hostBits ?? broadestNetworkHostBits }.max() ?? broadestNetworkHostBits
    }
    
    /// Both `/0` networks, an entry that bypassed validation, or an empty list.
    private static func coversEveryAddress(_ networks: [IPNetwork?]) -> Bool {
        guard !networks.isEmpty, !networks.contains(nil) else {
            return true
        }
        let everyFamily = networks.compactMap(\.self).filter { $0.hostBits == ($0.isIPv4 ? SchemaLimits.ipv4Bits : SchemaLimits.ipv6Bits) }
        return everyFamily.contains(where: \.isIPv4) && everyFamily.contains { !$0.isIPv4 }
    }
    
    private static func portCount(_ ranges: [PortRange]) -> Int {
        // An invalid range could hold any `Int`, and an empty list bypassed validation: both count as every port.
        guard !ranges.isEmpty, ranges.allSatisfy(\.isValid) else {
            return maximumPortCount
        }
        var total = 0
        var coveredUpTo = 0
        for range in ranges.sorted(by: { $0.first < $1.first }) where range.last > coveredUpTo {
            total += range.last - max(range.first - 1, coveredUpTo)
            coveredUpTo = range.last
        }
        return total
    }
}

extension PolicyRule {
    /// Whether every criterion of this rule lets it apply to `flow`. The
    /// criteria are joined with `MatchResult.and`, so a known contradiction in
    /// one field decides over an unknown field in another (ADR 0020 D4), and the
    /// joined result fails closed by action once (ADR 0016 D3).
    ///
    /// A priority outside ``PolicyLimits/priorityRange`` bypassed validation and
    /// could outrank every valid rule, so such a rule applies only as a `deny`
    /// (ADR 0021 D3, R3).
    func application(to flow: PolicyFlow) -> DecisionReason? {
        guard PolicyLimits.priorityRange.contains(priority) || action == .deny else {
            return nil
        }
        // Cheapest criteria first: `and` skips the rest after a `noMatch`.
        return application(
            match.evaluateTransport(flow.transport)
                .and(match.evaluatePort(flow.port))
                .and(match.application?.evaluate(flow.application) ?? .match)
                .and(match.evaluateNetwork(flow.address))
                .and(match.evaluateHost(flow.host))
        )
    }
    
    func applies(to flow: PolicyFlow) -> Bool {
        application(to: flow) != nil
    }
    
    /// The resolution order of ADR 0021 D1: higher priority, then the more
    /// specific rule, then a deny over an allow, then the lower identifier in
    /// byte order. Only two rules with equal identifiers and equal actions tie,
    /// and then either decides the same way.
    func outranks(_ other: PolicyRule) -> Bool {
        if rankedPriority != other.rankedPriority {
            return rankedPriority > other.rankedPriority
        }
        if match.specificity != other.match.specificity {
            return match.specificity > other.match.specificity
        }
        if action != other.action {
            return action == .deny
        }
        return identifier.utf8.lexicographicallyPrecedes(other.identifier.utf8)
    }
    
    /// A deny that bypassed validation ranks at the nearest bound of the range,
    /// so it neither wraps nor outranks a valid rule by more than the range allows.
    private var rankedPriority: Int {
        min(max(priority, PolicyLimits.priorityRange.lowerBound), PolicyLimits.priorityRange.upperBound)
    }
}

extension SecurityPolicy {
    /// The decision for one flow (ADR 0021). Array order carries no meaning:
    /// every permutation of ``rules`` gives the same decision (R1).
    ///
    /// One pass over at most ``PolicyLimits/maximumRuleCount`` rules with no
    /// allocation; specificity is computed once per rule, when the policy is
    /// built (R5). A policy over the limit bypassed validation and is denied
    /// without a scan. Audit rules are included and ``mode`` is not read, so this is
    /// the recorded decision only; internal, so nothing enforces it (ADR 0023 D1).
    func resolve(_ flow: PolicyFlow) -> PolicyDecision {
        // Validation refuses such a policy, so it is not a valid one and counts as no active
        // policy. No explanation is built here: a verdict comes only from a compiled snapshot.
        guard rules.count <= PolicyLimits.maximumRuleCount else {
            return .noActivePolicy
        }
        var best: (rule: PolicyRule, reason: DecisionReason)?
        for rule in rules {
            guard let reason = rule.application(to: flow) else {
                continue
            }
            if best.map({ rule.outranks($0.rule) }) ?? true {
                best = (rule, reason)
            }
        }
        guard let best else {
            return PolicyDecision(action: defaultAction, reason: .defaultAction, ruleIdentifier: nil)
        }
        return PolicyDecision(action: best.rule.action, reason: best.reason, ruleIdentifier: best.rule.identifier)
    }
}
