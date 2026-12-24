//
//  SafariRulesStatus.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// What the Safari extension reports about its block rules to the app.
///
/// Trust boundary: TB2. Any App Group member can forge the file, so it is for display only: no
/// protection decision and no fault log may depend on it. It holds closed sets, a revision, a count and times, never a host.
public struct SafariRulesStatus: SchemaBody {
    public static let schemaKind = SchemaKind.safariRulesStatus
    public static let supportedVersions = SchemaVersion.onlyV1
    public static let currentVersion = SchemaVersion.v1
    
    public enum State: String, Sendable, Codable {
        case serving
        case withdrawn
        case noPolicy
        /// The policy was refused and there is no accepted copy, so the installed rules stay.
        case kept
    }
    
    public enum Issue: String, Sendable, Codable {
        /// The policy needs more rules than the extension can serve.
        case overflow
        case policyRefused
        case recordFault
    }
    
    /// Whether Safari holds the served rules. WebKit can restore the old set and still report success.
    public enum Installation: String, Sendable, Codable {
        case pending
        case installed
        case failed
    }
    
    /// Present exactly when ``state`` is `serving`, as is ``ruleCount``.
    public let revision: Int64?
    public let ruleCount: Int?
    public let state: State
    public let issue: Issue?
    /// Present exactly when ``state`` is `serving` or `withdrawn`.
    public let installation: Installation?
    /// When this state and issue began. A repeated check and another revision keep it, so a lasting
    /// overflow stays one event.
    public let since: Date
    public let checkedAt: Date
    
    /// The extension checks every minute; an unchanged status is written again only this often.
    static let refreshInterval: TimeInterval = 10 * 60
    
    /// A report is a few hundred bytes, so a planted large file is refused before it is read.
    static let maximumFileSize = 4 * 1024
    
    /// Dates are rounded down to whole seconds, the only form ``SchemaCodec`` accepts.
    public init(
        state: State,
        revision: Int64? = nil,
        ruleCount: Int? = nil,
        issue: Issue? = nil,
        installation: Installation? = nil,
        since: Date,
        checkedAt: Date
    ) {
        self.state = state
        self.revision = revision
        self.ruleCount = ruleCount
        self.issue = issue
        self.installation = installation
        self.since = SchemaCodec.wholeSeconds(since)
        self.checkedAt = SchemaCodec.wholeSeconds(checkedAt)
    }
    
    /// The status after `reply`. `previous` is the last stored status, or `nil` when none is usable.
    public init(reply: SafariRulesReply, previous: SafariRulesStatus?, now: Date) {
        let state: State
        var revision: Int64?
        var ruleCount: Int?
        var issue: Issue?
        switch reply {
        case .rules(let compiled, let source):
            state = .serving
            revision = compiled.policyRevision
            ruleCount = compiled.rules.count
            issue = switch source {
            case .document(_, let fault): fault.map(Issue.init)
            case .acceptedCopy(let refusal): Issue(refusal)
            }
        case .withdrawn:
            state = .withdrawn
        case .unchanged(.noPolicyFile):
            state = .noPolicy
        case .unchanged(.noPrivateDirectory):
            (state, issue) = (.kept, .recordFault)
        case .unchanged(.tooManyRules):
            (state, issue) = (.kept, .overflow)
        case .unchanged(.refused(let refusal)):
            (state, issue) = (.kept, Issue(refusal))
        }
        let sameEvent = previous.flatMap { $0.state == state && $0.issue == issue ? $0 : nil }
        let sameRules = previous.flatMap { $0.state == state && $0.revision == revision && $0.ruleCount == ruleCount ? $0 : nil }
        self.init(
            state: state,
            revision: revision,
            ruleCount: ruleCount,
            issue: issue,
            installation: reply.servedPolicy == nil ? nil : sameRules?.installation ?? .pending,
            // The stored time can be ahead of a clock that was set back.
            since: min(sameEvent?.since ?? now, now),
            checkedAt: now
        )
    }
    
    /// The policy the extension last served, which an install report must name.
    public var servedPolicy: SafariServedPolicy? {
        switch state {
        case .serving: revision.map(SafariServedPolicy.revision)
        case .withdrawn: .withdrawn
        case .noPolicy, .kept: nil
        }
    }
    
    /// `nil` when `policy` is not the one last served: a late report says nothing about the current rules.
    public func recording(_ installation: Installation, of policy: SafariServedPolicy) -> SafariRulesStatus? {
        guard policy == servedPolicy else {
            return nil
        }
        return SafariRulesStatus(
            state: state,
            revision: revision,
            ruleCount: ruleCount,
            issue: issue,
            installation: installation,
            since: since,
            checkedAt: checkedAt
        )
    }
    
    // MARK: - File
    
    public enum Loaded: Sendable, Equatable {
        case absent
        case unreadable
        case status(SafariRulesStatus)
    }
    
    public static func load(from url: URL) -> Loaded {
        switch BoundedFileReader.read(at: url, maximum: maximumFileSize) {
        case .absent:
            .absent
        case .unreadable, .transient, .tooLarge:
            .unreadable
        case .data(let data):
            (try? SchemaCodec.decode(SafariRulesStatus.self, from: data)).map(Loaded.status) ?? .unreadable
        }
    }
    
    /// Stores what `change` makes of the stored status, unless that is `nil` or no news. The caller runs
    /// one call at a time. A status that cannot be read counts as none and is replaced; a planted
    /// directory that is not empty makes it throw. Returns whether it wrote.
    @discardableResult
    public static func update(at url: URL, _ change: (SafariRulesStatus?) -> SafariRulesStatus?) throws -> Bool {
        let loaded = load(from: url)
        var previous: SafariRulesStatus?
        if case .status(let stored) = loaded {
            previous = stored
        }
        guard let next = change(previous), next.isNews(after: previous) else {
            return false
        }
        let data = try SchemaCodec.encode(next)
        try PrivateFileWriter.prepareDirectory(url.deletingLastPathComponent())
        if loaded == .unreadable {
            PrivateFileWriter.removeEmptyDirectory(at: url)
        }
        try PrivateFileWriter.replace(url, with: data)
        return true
    }
    
    /// A stored check time in the future is news too, or a forged one would stop every later write.
    private func isNews(after previous: SafariRulesStatus?) -> Bool {
        guard let previous,
              state == previous.state, revision == previous.revision, ruleCount == previous.ruleCount,
              issue == previous.issue, installation == previous.installation
        else {
            return true
        }
        return !(0..<Self.refreshInterval).contains(checkedAt.timeIntervalSince(previous.checkedAt))
    }
    
    // MARK: - Schema
    
    public init(from decoder: any Decoder) throws {
        try SchemaCodec.requireCodec(decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(State.self, forKey: .state)
        revision = try container.decodeIfPresent(Int64.self, forKey: .revision)
        ruleCount = try container.decodeIfPresent(Int.self, forKey: .ruleCount)
        issue = try container.decodeIfPresent(Issue.self, forKey: .issue)
        installation = try container.decodeIfPresent(Installation.self, forKey: .installation)
        since = try container.decode(Date.self, forKey: .since)
        checkedAt = try container.decode(Date.self, forKey: .checkedAt)
    }
    
    /// Refuses a combination that the extension never writes.
    public func validate() throws(SchemaViolation) {
        let serves = state == .serving
        if let revision {
            try FieldRules.requireRevision(revision, at: SchemaPath.body, CodingKeys.revision)
        }
        guard (revision != nil) == serves else {
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.revision, reason: serves ? .missingRequired : .contradictory)
        }
        guard (ruleCount != nil) == serves else {
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.ruleCount, reason: serves ? .missingRequired : .contradictory)
        }
        if let ruleCount, !(0...SafariBlockingRules.maximumRuleCount).contains(ruleCount) {
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.ruleCount, reason: .contradictory)
        }
        let installs = serves || state == .withdrawn
        guard (installation != nil) == installs else {
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.installation, reason: installs ? .missingRequired : .contradictory)
        }
        switch (state, issue) {
        case (.kept, nil):
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.issue, reason: .missingRequired)
        case (.withdrawn, .some), (.noPolicy, .some):
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.issue, reason: .contradictory)
        default:
            break
        }
        guard since <= checkedAt else {
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.since, reason: .contradictory)
        }
    }
}

private extension SafariRulesStatus.Issue {
    init(_ refusal: URLFilterPolicyReader.Refusal) {
        self = switch refusal {
        case .tooManyKeywords: .overflow
        case .acceptedRecordUnreadable, .acceptedRecordNotStored, .acceptedRecordUnavailable: .recordFault
        case .noContainer, .unreadable, .tooLarge, .invalid, .staleRevision, .conflictingRevision,
             .missingAfterAccepted, .noUsablePolicy: .policyRefused
        }
    }
}
