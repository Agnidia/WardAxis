//
//  SafariBlockingRules.swift
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The `declarativeNetRequest` block rules of one policy, for the Safari Web Extension (ADR 0042 D1).
///
/// Trust boundary: TB2. The hosts are those of ``URLFilterKeywords``, so Safari and the URL filter
/// deny the same names. They come from validated lists only: letters, digits, hyphens and dots, and
/// the dots are escaped, so no host can widen its pattern.
public struct SafariBlockingRules: Sendable, Equatable {
    public struct Rule: Encodable, Sendable, Equatable {
        public struct Action: Encodable, Sendable, Equatable {
            public enum Kind: String, Encodable, Sendable {
                case block
            }
            
            public let type: Kind
        }
        
        public struct Condition: Encodable, Sendable, Equatable {
            public let regexFilter: String
            public let resourceTypes: [ResourceType]
        }
        
        public let id: Int
        public let priority: Int
        public let action: Action
        public let condition: Condition
    }
    
    /// Every resource type Safari supports. A rule lists them all, because Apple documents no default.
    public enum ResourceType: String, Encodable, Sendable, CaseIterable {
        case mainFrame = "main_frame"
        case subFrame = "sub_frame"
        case stylesheet
        case script
        case image
        case font
        case xmlhttprequest
        case ping
        case media
        case websocket
        case other
    }
    
    /// WebKit's limit for dynamic and session rules together.
    public static let maximumRuleCount = 30_000
    
    /// Matches `host` and its subdomains in the authority of a URL only: with user info, a port or the
    /// trailing dot of a fully qualified name. The `||host^` form of `urlFilter` misses
    /// `https://x@host/`, so one character in a link would open a denied site.
    private static func pattern(forHost host: String) -> String {
        #"^[^:]+://+([^/]*[@.])?"# + host.replacingOccurrences(of: ".", with: #"\."#) + #"\.?[:/]"#
    }
    
    /// In keyword order, with the IDs `1...n`.
    public let rules: [Rule]
    
    /// ``URLFilterKeywords/skippedRuleCount``
    public let skippedRuleCount: Int
    
    /// ``URLFilterKeywords/defaultDenyNotExpressible``
    public let defaultDenyNotExpressible: Bool
    
    /// `nil` when the policy needs more than ``maximumRuleCount`` rules, because a cut list would
    /// leave denied hosts open. Like ``URLFilterKeywords/compile(_:)``, it needs a validated policy.
    public static func compile(_ policy: SecurityPolicy) -> SafariBlockingRules? {
        let compiled = URLFilterKeywords.compile(policy)
        guard compiled.keywords.count <= maximumRuleCount else {
            return nil
        }
        let rules = compiled.keywords.enumerated().map { index, host in
            Rule(
                id: index + 1,
                priority: 1,
                action: Rule.Action(type: .block),
                condition: Rule.Condition(regexFilter: pattern(forHost: host), resourceTypes: ResourceType.allCases)
            )
        }
        return SafariBlockingRules(
            rules: rules,
            skippedRuleCount: compiled.skippedRuleCount,
            defaultDenyNotExpressible: compiled.defaultDenyNotExpressible
        )
    }
}

/// The one message the native handler of the Safari Web Extension answers (ADR 0042 D3).
public enum SafariRulesRequest {
    private static let message = ["request": "rules"]
    
    /// `message` is untrusted: another key, value or value type refuses it.
    public static func matches(_ message: Any?) -> Bool {
        message as? [String: String] == Self.message
    }
}

/// What the native handler of the Safari Web Extension answers (ADR 0042 D3).
///
/// Only an accepted policy replaces the installed rules. No file, a refused document and a policy
/// over the rule limit leave them, so deleting or damaging the document never lifts a block.
public enum SafariRulesReply: Sendable, Equatable {
    /// Why the installed rules stay. Fixed text, safe to log.
    public enum Reason: Sendable, Equatable {
        case noPolicyFile
        case refused(URLFilterPolicyReader.Refusal)
        case tooManyRules
        
        public var logDescription: String {
            switch self {
            case .noPolicyFile: "no policy file"
            case .refused(let refusal): refusal.logDescription
            case .tooManyRules: "policy needs too many rules"
            }
        }
    }
    
    case rules(SafariBlockingRules)
    case unchanged(Reason)
    
    public init(_ outcome: URLFilterPolicyReader.Outcome) {
        switch outcome {
        case .absent:
            self = .unchanged(.noPolicyFile)
        case .refused(let refusal):
            self = .unchanged(.refused(refusal))
        case .accepted(let policy):
            self = SafariBlockingRules.compile(policy).map(Self.rules) ?? .unchanged(.tooManyRules)
        }
    }
    
    /// The JSON the background script reads, with sorted keys. It holds the rules or the status
    /// `unchanged`, and never the reason.
    public func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try String(decoding: encoder.encode(self), as: UTF8.self)
    }
}

extension SafariRulesReply: Encodable {
    private enum CodingKeys: String, CodingKey {
        case status
        case rules
    }
    
    private enum Status: String, Encodable {
        case rules
        case unchanged
    }
    
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .rules(let compiled):
            try container.encode(Status.rules, forKey: .status)
            try container.encode(compiled.rules, forKey: .rules)
        case .unchanged:
            try container.encode(Status.unchanged, forKey: .status)
        }
    }
}
