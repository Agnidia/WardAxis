//
//  ProviderDiagnostics.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import WardAxisCore
import WardAxisPolicy

/// What the content filter provider reports about itself to the app (TB2).
///
/// Closed sets, revision numbers and whole-second dates only. The record holds no policy
/// identifier, which the issuer chooses (ADR 0024 D3), and no OS error text, so the
/// app can show it as it is.
public struct ProviderDiagnostics: SchemaBody, Hashable {
    public static let schemaKind = SchemaKind.providerDiagnostics
    public static let supportedVersions = SchemaVersion.onlyV1
    public static let currentVersion = SchemaVersion.v1

    public enum State: String, Sendable, Codable, Hashable {
        case running
        case stopped
    }

    public enum PolicyKind: String, Sendable, Codable, Hashable {
        /// The audit baseline: no vendor policy was saved.
        case baseline
        case vendor
        /// Nothing is published, so a running filter denies every flow.
        case none
    }

    /// The policy the provider enforces. `none` means every flow is denied while it runs.
    public enum ActivePolicy: Sendable, Hashable {
        case baseline
        case vendor(revision: Int64)
        case none
    }

    public enum ErrorKind: String, Sendable, Codable, Hashable {
        case policyNotData
        case policyInvalid
        case policyReplayRefused
        case startFailed
    }

    public struct LastError: Sendable, Hashable, Codable {
        public let kind: ErrorKind
        public let occurredAt: Date

        public init(kind: ErrorKind, occurredAt: Date) {
            self.kind = kind
            self.occurredAt = occurredAt
        }
    }

    public let state: State
    public let policy: PolicyKind
    /// Present exactly when ``policy`` is `vendor`.
    public let policyRevision: Int64?
    public let lastError: LastError?
    /// Present exactly when ``state`` is `running`.
    public let startedAt: Date?

    /// Dates are rounded down to whole seconds, the only form ``SchemaCodec`` accepts.
    public init(state: State, policy: ActivePolicy, lastError: LastError?, startedAt: Date?) {
        self.state = state
        switch policy {
        case .baseline:
            self.policy = .baseline
            policyRevision = nil
        case .vendor(let revision):
            self.policy = .vendor
            policyRevision = revision
        case .none:
            self.policy = .none
            policyRevision = nil
        }
        self.lastError = lastError.map { LastError(kind: $0.kind, occurredAt: Self.wholeSeconds($0.occurredAt)) }
        self.startedAt = startedAt.map(Self.wholeSeconds)
    }

    public init(from decoder: any Decoder) throws {
        try SchemaCodec.requireCodec(decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(State.self, forKey: .state)
        policy = try container.decode(PolicyKind.self, forKey: .policy)
        policyRevision = try container.decodeIfPresent(Int64.self, forKey: .policyRevision)
        lastError = try container.decodeIfPresent(LastError.self, forKey: .lastError)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
    }

    /// Refuses a combination that no recorder writes, so a forged or damaged reply never reads as healthy.
    public func validate() throws(SchemaViolation) {
        switch (policy, policyRevision) {
        case (.vendor, .some(let revision)):
            guard revision >= SchemaLimits.minimumRevision else {
                throw SchemaViolation(at: SchemaPath.body, CodingKeys.policyRevision, reason: .outOfRange)
            }
        case (.vendor, nil):
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.policyRevision, reason: .missingRequired)
        case (.baseline, .some), (.none, .some):
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.policyRevision, reason: .contradictory)
        case (.baseline, nil), (.none, nil):
            break
        }
        switch (state, startedAt) {
        case (.running, nil):
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.startedAt, reason: .missingRequired)
        case (.stopped, .some):
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.startedAt, reason: .contradictory)
        case (.running, .some), (.stopped, nil):
            break
        }
        // A stopped provider enforces nothing, so a policy claim would read as one in force.
        if state == .stopped, policy != .none {
            throw SchemaViolation(at: SchemaPath.body, CodingKeys.policy, reason: .contradictory)
        }
    }

    /// The policy as a value; ``validate()`` guarantees the revision for `vendor`.
    public var activePolicy: ActivePolicy {
        switch policy {
        case .baseline: .baseline
        case .vendor: .vendor(revision: policyRevision ?? SchemaLimits.minimumRevision)
        case .none: .none
        }
    }

    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

public extension ProviderDiagnostics.ActivePolicy {
    /// What a store holds: no snapshot denies every flow, and the loader's baseline is the audit baseline.
    init(snapshot: PolicySnapshot?) {
        guard let snapshot else {
            self = .none
            return
        }
        self = FilterPolicyLoader.isBaseline(snapshot) ? .baseline : .vendor(revision: snapshot.revision)
    }
}

/// Keeps the provider's record in memory, behind a lock of its own.
///
/// Trust boundary: TB2 for what it feeds, TB10 for where it runs. It is never taken
/// by ``FilterLifecycle/decide(_:)``, so a diagnostics read never delays a flow. The
/// record is lost when the extension restarts; the last error of an earlier run
/// does not survive it.
public final class ProviderDiagnosticsRecorder: Sendable {
    private struct Record {
        var state = ProviderDiagnostics.State.stopped
        var policy = ProviderDiagnostics.ActivePolicy.none
        var lastError: ProviderDiagnostics.LastError?
        var startedAt: Date?
    }

    private let record = Mutex(Record())
    private let clock: @Sendable () -> Date

    public init(clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
    }

    /// A recorder that never ran reports a stopped provider.
    public var diagnostics: ProviderDiagnostics {
        record.withLock { record in
            ProviderDiagnostics(state: record.state, policy: record.policy, lastError: record.lastError, startedAt: record.startedAt)
        }
    }

    /// `snapshot` is what the store holds after the start, so a refusal reads as `none`.
    func recordStart(_ outcome: FilterPolicyLoader.Outcome, snapshot: PolicySnapshot?) {
        let now = clock()
        record.withLock { record in
            record.state = .running
            record.startedAt = now
            record.policy = ProviderDiagnostics.ActivePolicy(snapshot: snapshot)
            if let kind = Self.errorKind(of: outcome) {
                record.lastError = ProviderDiagnostics.LastError(kind: kind, occurredAt: now)
            }
        }
    }

    /// Ignored while stopped: a policy on a stopped record fails `validate()`, and the
    /// app would then read every reply as invalid until the next start.
    func recordUpdate(_ outcome: FilterPolicyLoader.UpdateOutcome, snapshot: PolicySnapshot?) {
        let now = clock()
        record.withLock { record in
            guard record.state == .running else { return }
            record.policy = ProviderDiagnostics.ActivePolicy(snapshot: snapshot)
            if let kind = Self.errorKind(of: outcome) {
                record.lastError = ProviderDiagnostics.LastError(kind: kind, occurredAt: now)
            }
        }
    }

    /// The system refused to start the filter. The provider is stopped, and the error is kept.
    func recordStartFailure() {
        let now = clock()
        record.withLock { record in
            Self.stop(&record)
            record.lastError = ProviderDiagnostics.LastError(kind: .startFailed, occurredAt: now)
        }
    }

    /// Keeps ``ProviderDiagnostics/lastError``: a stop does not explain an earlier failure away.
    func recordStop() {
        record.withLock { Self.stop(&$0) }
    }

    private static func stop(_ record: inout Record) {
        record.state = .stopped
        record.policy = .none
        record.startedAt = nil
    }

    private static func errorKind(of outcome: FilterPolicyLoader.Outcome) -> ProviderDiagnostics.ErrorKind? {
        switch outcome {
        case .vendor, .baseline, .unchanged: nil
        case .refused(let refusal): errorKind(of: refusal)
        }
    }

    private static func errorKind(of outcome: FilterPolicyLoader.UpdateOutcome) -> ProviderDiagnostics.ErrorKind? {
        switch outcome {
        case .vendor, .unchanged, .resetToBaseline: nil
        case .replayRefused: .policyReplayRefused
        case .refused(let refusal): errorKind(of: refusal)
        }
    }

    private static func errorKind(of refusal: FilterPolicyLoader.Refusal) -> ProviderDiagnostics.ErrorKind {
        switch refusal {
        case .notData: .policyNotData
        case .invalid: .policyInvalid
        }
    }
}
