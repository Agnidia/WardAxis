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

    public init(initial: PolicySnapshot? = nil) {
        active = Mutex(initial)
    }

    /// Read once per flow and keep the value, so one flow never sees two policies.
    public var current: PolicySnapshot? {
        active.withLock { $0 }
    }

    /// Denies every flow until the first valid policy, so a missing policy never allows (ADR 0022 D4).
    public func resolve(_ flow: PolicyFlow) -> PolicyDecision {
        current?.resolve(flow) ?? PolicyDecision(action: .deny, ruleIdentifier: nil)
    }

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
