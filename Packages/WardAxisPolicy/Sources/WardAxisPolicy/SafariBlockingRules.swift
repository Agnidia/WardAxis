//
//  SafariBlockingRules.swift
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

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
    
    /// The revision of the policy these rules come from.
    public let policyRevision: Int64
    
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
            policyRevision: policy.revision,
            skippedRuleCount: compiled.skippedRuleCount,
            defaultDenyNotExpressible: compiled.defaultDenyNotExpressible
        )
    }
}

/// The policy a reply serves, as the background script echoes it in its install report.
public enum SafariServedPolicy: Sendable, Equatable {
    case revision(Int64)
    case withdrawn
    
    private static let withdrawnText = "withdrawn"
    private static let maximumDigits = 19
    
    /// `text` is untrusted: one spelling per value, so `07` or `+7` is refused.
    public init?(text: String) {
        if text == Self.withdrawnText {
            self = .withdrawn
            return
        }
        guard FieldRules.isCanonicalDecimal(Array(text.utf8), maximumDigits: Self.maximumDigits),
              let revision = Int64(text), revision >= SchemaLimits.minimumRevision
        else {
            return nil
        }
        self = .revision(revision)
    }
    
    /// Text, because a JavaScript number cannot hold every `Int64`.
    public var text: String {
        switch self {
        case .revision(let revision): String(revision)
        case .withdrawn: Self.withdrawnText
        }
    }
}

/// The two messages the native handler of the Safari Web Extension takes (ADR 0042 D3, ADR 0044 D3).
public enum SafariRulesRequest: Sendable, Equatable {
    /// `{"request":"rules"}`
    case rules
    /// `{"report":"installed","policy":"7"}`: whether Safari holds the rules of that policy.
    /// Never `pending`.
    case report(SafariRulesStatus.Installation, SafariServedPolicy)
    
    /// The answer to a report. It says nothing about what the handler did with it.
    public static let reportAcknowledgement = #"{"status":"received"}"#
    
    /// `message` is untrusted: another key, value or value type refuses it.
    public init?(message: Any?) {
        guard let fields = message as? [String: String] else {
            return nil
        }
        if fields == ["request": "rules"] {
            self = .rules
            return
        }
        guard fields.count == 2,
              let policy = fields["policy"].flatMap(SafariServedPolicy.init(text:)),
              let installation = fields["report"].flatMap(SafariRulesStatus.Installation.init(rawValue:)),
              installation != .pending
        else {
            return nil
        }
        self = .report(installation, policy)
    }
}

/// What the native handler of the Safari Web Extension answers (ADR 0042 D3, ADR 0043 D2, D3).
///
/// Only an accepted policy replaces the installed rules, and only the app's withdrawal clears them. A
/// deleted, damaged, replayed or older document lifts no block.
public enum SafariRulesReply: Sendable, Equatable {
    /// Why the installed rules stay. Fixed text, safe to log.
    public enum Reason: Sendable, Equatable {
        case noPolicyFile
        case noPrivateDirectory
        case refused(URLFilterPolicyReader.Refusal)
        case tooManyRules
        
        public var logDescription: String {
            switch self {
            case .noPolicyFile: "no policy file"
            case .noPrivateDirectory: "no private directory"
            case .refused(let refusal): refusal.logDescription
            case .tooManyRules: "policy needs too many rules"
            }
        }
    }
    
    /// Which policy the rules come from.
    public enum Source: Sendable, Equatable {
        /// The document of the App Group. `isNew` when it replaced the record of the accepted policy;
        /// `fault` names a problem of that record.
        case document(isNew: Bool, fault: URLFilterPolicyReader.Refusal?)
        /// The extension's own copy, because the document was refused.
        case acceptedCopy(URLFilterPolicyReader.Refusal)
    }
    
    case rules(SafariBlockingRules, Source)
    /// The app withdrew the policy: the installed rules go.
    case withdrawn
    case unchanged(Reason)
    
    /// Weighs `outcome` against the record at `recordURL` and stores a newly accepted policy there.
    /// The caller runs one call at a time, because the record is read and replaced here.
    ///
    /// The withdrawal holds unless the document is accepted: a damaged or older one must not bring the
    /// rules back. A missing document never serves the accepted copy, so cleared rules stay cleared when
    /// the marker goes too.
    public init(_ outcome: URLFilterPolicyReader.Outcome, isWithdrawn: Bool, recordURL: URL?) {
        let reply = Self.weighed(outcome, recordURL: recordURL)
        if isWithdrawn {
            guard case .rules(_, .document) = reply else {
                self = .withdrawn
                return
            }
        }
        self = reply
    }
    
    private static func weighed(_ outcome: URLFilterPolicyReader.Outcome, recordURL: URL?) -> SafariRulesReply {
        if outcome == .absent {
            return .unchanged(.noPolicyFile)
        }
        guard let recordURL else {
            return .unchanged(.noPrivateDirectory)
        }
        let accepted = URLFilterAcceptedPolicy.load(from: recordURL)
        do throws(URLFilterPolicyReader.Refusal) {
            // No tag: the background script compares the rules itself, so the policy is always served.
            let decision = try URLFilterPolicyReader.adopt(outcome, accepted: accepted, recordURL: recordURL, existingTag: nil)
            return reply(to: decision, outcome: outcome, accepted: accepted)
        } catch {
            return .unchanged(.refused(overflows(outcome, after: error) ? .tooManyKeywords : error))
        }
    }
    
    /// Without a usable record the reader names only that fault, and an overflow must still be reported.
    private static func overflows(_ outcome: URLFilterPolicyReader.Outcome, after refusal: URLFilterPolicyReader.Refusal) -> Bool {
        guard refusal == .noUsablePolicy, case .accepted(let policy) = outcome else {
            return false
        }
        return URLFilterPrefilter(policy: policy) == nil
    }
    
    private static func reply(
        to decision: URLFilterPolicyReader.Decision,
        outcome: URLFilterPolicyReader.Outcome,
        accepted: URLFilterAcceptedPolicy.Loaded
    ) -> SafariRulesReply {
        switch (decision.source, outcome, accepted) {
        case (.appGroup, .accepted(let policy), _):
            return rules(of: policy, .document(isNew: decision.record != nil, fault: decision.reason))
        case (.acceptedCopy, _, .accepted(let record, _)):
            let reason = decision.reason ?? .noUsablePolicy
            return record.policy().map { rules(of: $0, .acceptedCopy(reason)) } ?? .unchanged(.refused(reason))
        default:
            // Nothing was ever accepted, so there is no policy to serve.
            return .unchanged(.refused(decision.reason ?? .noUsablePolicy))
        }
    }
    
    private static func rules(of policy: SecurityPolicy, _ source: Source) -> SafariRulesReply {
        SafariBlockingRules.compile(policy).map { .rules($0, source) } ?? .unchanged(.tooManyRules)
    }

#if canImport(Darwin)
    /// The reply for the App Group that `bundle` names, with the record in the extension's own container.
    public static func current(for bundle: Bundle) -> SafariRulesReply {
        let outcome = URLFilterPolicyReader.readAppGroup(of: bundle)
        let isWithdrawn = URLFilterPolicyLocation.appGroupContainer(in: bundle).map {
            URLFilterPolicyLocation.isWithdrawn(at: URLFilterPolicyLocation.withdrawalURL(inContainer: $0))
        } ?? false
        return SafariRulesReply(outcome, isWithdrawn: isWithdrawn, recordURL: URLFilterAcceptedPolicy.privateRecordURL())
    }
#endif

    /// `nil` when the installed rules stay.
    public var servedPolicy: SafariServedPolicy? {
        switch self {
        case .rules(let compiled, _): .revision(compiled.policyRevision)
        case .withdrawn: .withdrawn
        case .unchanged: nil
        }
    }
    
    /// The JSON the background script reads, with sorted keys. It holds the rules with their
    /// policy, or the status `unchanged` and never the reason.
    public func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try String(decoding: encoder.encode(self), as: UTF8.self)
    }
}

extension SafariRulesReply: Encodable {
    private enum CodingKeys: String, CodingKey {
        case status
        case policy
        case rules
    }
    
    private enum Status: String, Encodable {
        case rules
        case unchanged
    }
    
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(servedPolicy?.text, forKey: .policy)
        switch self {
        case .rules(let compiled, _):
            try container.encode(Status.rules, forKey: .status)
            try container.encode(compiled.rules, forKey: .rules)
        case .withdrawn:
            try container.encode(Status.rules, forKey: .status)
            try container.encode([SafariBlockingRules.Rule](), forKey: .rules)
        case .unchanged:
            try container.encode(Status.unchanged, forKey: .status)
        }
    }
}
