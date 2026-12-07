//
//  SecurityPolicy.swift
//
//  Created on 27.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// A security policy: data only, with no expression or control flow (ADR 0010 D3).
///
/// Decode it only through ``SchemaCodec``; the rules it must satisfy are in ADR 0015.
public struct SecurityPolicy: SchemaBody {
    public static let schemaKind = SchemaKind.securityPolicy
    public static let supportedVersions = SchemaVersion.onlyV1
    public static let currentVersion = SchemaVersion.v1
    
    public let identifier: String
    
    /// Grows with every change the issuer makes; ``PolicySnapshotStore`` refuses one not above the active revision.
    public let revision: Int64
    
    /// Required, so a reader never guesses between enforcing and only reporting.
    public let mode: PolicyMode
    
    /// The action when no rule matches. Required, so a policy never inherits a fail-open default.
    public let defaultAction: PolicyAction
    
    /// Array order carries no meaning; precedence comes from ``PolicyRule/priority``
    /// and the resolution order of ADR 0021 D1.
    public let rules: [PolicyRule]
    
    /// Upstream resolvers in preference order. An enforcing DNS proxy sends every query to the
    /// first one and never falls back to the resolver the application addressed; later entries
    /// are reserved for failover. An audit policy records and never changes traffic (ADR 0023),
    /// so it applies none. Absent means the proxy keeps the resolver the application addressed.
    public let dnsResolvers: [DNSResolverEndpoint]?
    
    public init(
        identifier: String,
        revision: Int64,
        mode: PolicyMode,
        defaultAction: PolicyAction,
        rules: [PolicyRule],
        dnsResolvers: [DNSResolverEndpoint]? = nil
    ) {
        self.identifier = identifier
        self.revision = revision
        self.mode = mode
        self.defaultAction = defaultAction
        self.rules = rules
        self.dnsResolvers = dnsResolvers
    }
    
    public init(from decoder: any Decoder) throws {
        try SchemaCodec.requireCodec(decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        identifier = try container.decode(String.self, forKey: .identifier)
        revision = try container.decode(Int64.self, forKey: .revision)
        mode = try container.decode(PolicyMode.self, forKey: .mode)
        defaultAction = try container.decode(PolicyAction.self, forKey: .defaultAction)
        rules = try container.decode([PolicyRule].self, forKey: .rules)
        dnsResolvers = try container.decodeIfPresent([DNSResolverEndpoint].self, forKey: .dnsResolvers)
    }
    
    public func validate() throws(SchemaViolation) {
        try FieldRules.requireIdentifier(identifier, at: SchemaPath.body, CodingKeys.identifier)
        try FieldRules.requireRevision(revision, at: SchemaPath.body, CodingKeys.revision)
        let rulesPath = SchemaPath.member(SchemaPath.body, CodingKeys.rules)
        guard rules.count <= PolicyLimits.maximumRuleCount else {
            throw SchemaViolation(path: rulesPath, reason: .tooMany)
        }
        var seen = Set<String>()
        for (index, rule) in rules.enumerated() {
            let path = SchemaPath.index(rulesPath, index)
            try rule.validate(at: path)
            // The rule identifier is the last tie-breaker of precedence, so it must be unique.
            guard seen.insert(rule.identifier).inserted else {
                throw SchemaViolation(path: PolicyRule.identifierPath(at: path), reason: .duplicate)
            }
        }
        try validateResolvers()
    }
    
    /// An empty list is refused rather than read as "no resolver configured": absence is the only way to say that.
    private func validateResolvers() throws(SchemaViolation) {
        guard let dnsResolvers else {
            return
        }
        let path = SchemaPath.member(SchemaPath.body, CodingKeys.dnsResolvers)
        guard !dnsResolvers.isEmpty else {
            throw SchemaViolation(path: path, reason: .missingRequired)
        }
        guard dnsResolvers.count <= PolicyLimits.maximumDNSResolvers else {
            throw SchemaViolation(path: path, reason: .tooMany)
        }
        var seen = Set<DNSResolverEndpoint>()
        for (index, resolver) in dnsResolvers.enumerated() {
            let entryPath = SchemaPath.index(path, index)
            try resolver.validate(at: entryPath)
            guard seen.insert(resolver).inserted else {
                throw SchemaViolation(path: entryPath, reason: .duplicate)
            }
        }
    }
}
