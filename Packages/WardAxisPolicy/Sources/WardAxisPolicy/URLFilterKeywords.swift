//
//  URLFilterKeywords.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The host names the URL filter blocks for one policy (ADR 0038 D1).
///
/// Trust boundary: TB15. The extension builds its prefilter from this set and the PIR database
/// tool builds its keyword rows from it. One compiler for both sides keeps the two from
/// disagreeing, and a name in one but not the other is never denied.
///
/// The URL filter enumerates the host hierarchy and has no allow list, so a keyword blocks the
/// host and every subdomain. That widens a deny, the fail-closed direction (ADR 0038 D1).
public struct URLFilterKeywords: Sendable, Equatable {
    /// Sorted, without duplicates: lowercase ASCII host names, `*.` removed.
    public let keywords: [String]
    
    /// Enforcing deny rules with no usable host, which the URL filter cannot evaluate.
    public let skippedRuleCount: Int
    
    /// The policy denies by default. The URL filter allows what it does not list, so the app reports it.
    public let defaultDenyNotExpressible: Bool
    
    /// Reads a policy that passed ``SecurityPolicy/validate()``, which ``SchemaCodec`` runs on every
    /// decode: its rule and host counts are then bounded by ``PolicyLimits``. A policy built in code
    /// must be validated first, or the result is not bounded.
    ///
    /// A host comes from the validated list of its rule only, so an entry that bypassed validation
    /// never becomes a keyword.
    public static func compile(_ policy: SecurityPolicy) -> URLFilterKeywords {
        // An audit policy never changes traffic (ADR 0023).
        guard policy.mode == .enforce else {
            return URLFilterKeywords(keywords: [], skippedRuleCount: 0, defaultDenyNotExpressible: false)
        }
        var unique = Set<String>()
        var skipped = 0
        for rule in policy.rules where rule.enabled && !rule.audit && rule.action == .deny {
            guard let patterns = rule.match.compiledHosts?.patterns, !patterns.isEmpty else {
                skipped += 1
                continue
            }
            for pattern in patterns {
                unique.insert(pattern.hasPrefix("*.") ? String(pattern.dropFirst(2)) : pattern)
            }
        }
        return URLFilterKeywords(
            keywords: unique.sorted(),
            skippedRuleCount: skipped,
            defaultDenyNotExpressible: policy.defaultAction == .deny
        )
    }
}
