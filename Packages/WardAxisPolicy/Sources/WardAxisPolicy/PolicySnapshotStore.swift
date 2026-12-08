//
//  PolicySnapshotStore.swift
//
//  Created on 28.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import WardAxisCore

/// Holds schema paths and revisions only, so it is safe to log with `privacy: .public`.
public enum PolicyPublishError: Error, Sendable, Equatable {
    case invalid(SchemaError)
    
    /// Not newer than the active snapshot: a replay or a rollback (ADR 0022 D3).
    case stale(activeRevision: Int64, offeredRevision: Int64)
}

/// The active snapshot of one enforcement component; only a newer valid policy replaces it (ADR 0022).
/// A lock, not an actor: a provider decides a flow in a synchronous callback that must not wait (TB10).
public final class PolicySnapshotStore: Sendable {
    private let active: Mutex<PolicySnapshot?>
    private let onAuditOnly: (@Sendable (PolicyVerdict) -> Void)?
    
    /// `onAuditOnly` runs synchronously on the decision path, outside the lock, for each
    /// ``PolicyVerdict/isAuditOnly`` verdict. It must not block or do I/O (TB10, ADR 0023 D2).
    public init(initial: PolicySnapshot? = nil, onAuditOnly: (@Sendable (PolicyVerdict) -> Void)? = nil) {
        active = Mutex(initial)
        self.onAuditOnly = onAuditOnly
    }
    
    /// For inspection only; a flow is decided through ``decide(_:)``, which reports audit-only verdicts.
    public var current: PolicySnapshot? {
        active.withLock { $0 }
    }
    
    /// Denies every flow in enforce mode until the first valid policy, so neither a
    /// missing policy nor audit mode without one ever allows (ADR 0022 D4, ADR 0023 D3).
    /// Reads ``current`` once, so one call never sees two policies.
    public func decide(_ flow: PolicyFlow) -> PolicyVerdict {
        decide(flow, on: current)
    }
    
    /// Decides on a snapshot the caller read earlier, and reports audit-only verdicts as
    /// ``decide(_:)`` does. A caller that decides two things for one request (a question and
    /// the aliases of its answer) reads ``current`` once and decides both on it, so a publish
    /// in between cannot split the request across two revisions. `nil` is the no-snapshot deny.
    public func decide(_ flow: PolicyFlow, on snapshot: PolicySnapshot?) -> PolicyVerdict {
        let verdict = snapshot?.decide(flow) ?? Self.noSnapshotVerdict
        if verdict.isAuditOnly {
            onAuditOnly?(verdict)
        }
        return verdict
    }
    
    private static let noSnapshotVerdict = PolicyVerdict(
        decision: .noActivePolicy,
        enforcedDecision: .noActivePolicy,
        mode: .enforce,
        policyIdentifier: nil,
        revision: nil
    )
    
    /// On any refusal the active snapshot stays (ADR 0022 D2). A revision not above
    /// the active one is refused whatever the identifier, so a replay cannot roll back (D3).
    @discardableResult
    public func publish(_ policy: SecurityPolicy) throws(PolicyPublishError) -> PolicySnapshot {
        let snapshot: PolicySnapshot
        do {
            snapshot = try PolicySnapshot(compiling: policy)
        } catch {
            throw .invalid(error)
        }
        // Check and swap in one critical section, so a slower older publisher cannot win.
        let refusal: PolicyPublishError? = active.withLock { active in
            if let current = active, snapshot.revision <= current.revision {
                return .stale(activeRevision: current.revision, offeredRevision: snapshot.revision)
            }
            active = snapshot
            return nil
        }
        if let refusal {
            throw refusal
        }
        return snapshot
    }
    
    /// Publishes `policy` as the first real policy: while the active snapshot is the audit baseline, a
    /// revision at or above the baseline's replaces it, so a first document of the lowest revision is
    /// enforced and not read as a repeat of the baseline. Once another snapshot is active this is
    /// ``publish(_:)``: the revision must exceed it. The check and the swap are one critical section.
    @discardableResult
    func publishReplacingBaseline(_ policy: SecurityPolicy) throws(PolicyPublishError) -> PolicySnapshot {
        let snapshot: PolicySnapshot
        do {
            snapshot = try PolicySnapshot(compiling: policy)
        } catch {
            throw .invalid(error)
        }
        let refusal: PolicyPublishError? = active.withLock { active in
            if let current = active, !ProviderPolicyLoader.isBaseline(current), snapshot.revision <= current.revision {
                return .stale(activeRevision: current.revision, offeredRevision: snapshot.revision)
            }
            active = snapshot
            return nil
        }
        if let refusal {
            throw refusal
        }
        return snapshot
    }
    
    /// A refusal by the source keeps the active snapshot, as ``PolicySourceProtocol`` requires.
    @discardableResult
    public func publish(from source: some PolicySourceProtocol) async throws(PolicyPublishError) -> PolicySnapshot {
        let policy: SecurityPolicy
        do {
            policy = try await source.currentPolicy()
        } catch {
            throw .invalid(error)
        }
        return try publish(policy)
    }
}
