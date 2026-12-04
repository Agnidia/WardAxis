//
//  FilterPolicyLoader.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy

/// Keys of the content filter's `vendorConfiguration`, shared by the app that saves it
/// and the provider that reads it (ADR 0026 D2, ADR 0027 D2).
public enum FilterVendorConfiguration {
    /// A `SecurityPolicy` document as `SchemaCodec` encodes it, as `Data`.
    public static let policyKey = "policy"
}

/// Publishes the policy a provider starts with (ADR 0027 D2).
///
/// Trust boundary: TB4. The saved configuration is written by the app, but the
/// document still passes the bounded `SchemaCodec` decode and snapshot validation.
/// Only an absent document starts ``baseline``, an audit policy that allows every
/// flow, so turning filtering on before any policy exists never cuts the Mac off the
/// network. A document that is present but refused publishes nothing: the empty
/// store denies every flow, so a broken policy never switches enforcement off.
public enum FilterPolicyLoader {
    /// What ``load(vendorConfiguration:into:)`` published, for the start log.
    public enum Outcome: Sendable, Equatable {
        /// The saved document was published. The identifier is issuer-chosen, so log it `.private`.
        case vendor(identifier: String, revision: Int64)
        /// No document was saved.
        case baseline
        /// A document was saved and refused; nothing was published.
        case refused(Refusal)
        /// The store already held a snapshot, which stays active.
        case unchanged(PolicyPublishError)
    }
    
    /// Holds schema paths and revisions only, so it is safe to log with `privacy: .public`.
    public enum Refusal: Sendable, Equatable {
        /// The configuration holds the policy key with a value that is not `Data`.
        case notData
        /// The document failed the bounded decode or snapshot validation.
        case invalid(PolicyPublishError)
    }
    
    /// Revision 1, the lowest valid one, so every issued policy replaces it.
    public static let baseline = SecurityPolicy(
        identifier: "wardaxis.baseline.audit",
        revision: 1,
        mode: .audit,
        defaultAction: .allow,
        rules: []
    )
    
    /// Publishes the start policy into `store`. Call it once per filter start, on a fresh
    /// store and before the filter receives flows: on a store that already holds a
    /// snapshot, an absent or stale document leaves that snapshot active (``Outcome/unchanged(_:)``).
    @discardableResult
    public static func load(vendorConfiguration: [String: Any]?, into store: PolicySnapshotStore) -> Outcome {
        switch vendorConfiguration?[FilterVendorConfiguration.policyKey] {
        case nil:
            do {
                try store.publish(baseline)
                return .baseline
            } catch {
                return .unchanged(error)
            }
        case let document as Data:
            do {
                let (identifier, revision) = try publishVendor(document, into: store)
                return .vendor(identifier: identifier, revision: revision)
            } catch .stale(let active, let offered) {
                return .unchanged(.stale(activeRevision: active, offeredRevision: offered))
            } catch {
                return .refused(.invalid(error))
            }
        default:
            return .refused(.notData)
        }
    }
    
    /// What ``update(vendorConfiguration:into:)`` did to a running store (ADR 0028).
    public enum UpdateOutcome: Sendable, Equatable {
        /// A newer document was published. The identifier is issuer-chosen, so log it `.private`.
        case vendor(identifier: String, revision: Int64)
        /// The document has the active revision, or there is none and the baseline is active.
        case unchanged
        /// The document is older than the active snapshot, which stays (ADR 0022 D3).
        case replayRefused(activeRevision: Int64, offeredRevision: Int64)
        /// The document was removed. The caller must start a new store on the baseline.
        case resetToBaseline
        /// The document was refused. The caller must replace the store with an empty one.
        case refused(Refusal)
    }
    
    /// Applies a changed configuration to a running `store` (ADR 0028).
    ///
    /// Trust boundary: TB4. A store never drops its snapshot, so the two outcomes that take
    /// the active policy away publish nothing and leave the new store to the caller.
    public static func update(vendorConfiguration: [String: Any]?, into store: PolicySnapshotStore) -> UpdateOutcome {
        switch vendorConfiguration?[FilterVendorConfiguration.policyKey] {
        case nil:
            return isBaseline(store.current) ? .unchanged : .resetToBaseline
        case let document as Data:
            do {
                let (identifier, revision) = try publishVendor(document, into: store)
                return .vendor(identifier: identifier, revision: revision)
            } catch .stale(let active, let offered) {
                // The same revision comes back with every save that changes another field,
                // such as the enabled flag. A changed document must carry a newer revision.
                return active == offered ? .unchanged : .replayRefused(activeRevision: active, offeredRevision: offered)
            } catch {
                return .refused(.invalid(error))
            }
        default:
            return .refused(.notData)
        }
    }
    
    private static func isBaseline(_ snapshot: PolicySnapshot?) -> Bool {
        snapshot?.identifier == baseline.identifier && snapshot?.revision == baseline.revision
    }
    
    private static func publishVendor(
        _ document: Data,
        into store: PolicySnapshotStore
    ) throws(PolicyPublishError) -> (identifier: String, revision: Int64) {
        let policy: SecurityPolicy
        do {
            policy = try SchemaCodec.decode(SecurityPolicy.self, from: document)
        } catch {
            throw .invalid(error)
        }
        let snapshot = try store.publish(policy)
        return (snapshot.identifier, snapshot.revision)
    }
    
    /// The issuer-chosen identifier makes the line `.private`.
    fileprivate static func vendorLogDescription(identifier: String, revision: Int64) -> String {
        "vendor policy \(identifier) revision \(revision)"
    }
}

public extension FilterPolicyLoader.Outcome {
    /// Identifiers, revisions and schema paths only; issuer-chosen identifiers make it `.private`.
    var logDescription: String {
        switch self {
        case .vendor(let identifier, let revision): FilterPolicyLoader.vendorLogDescription(identifier: identifier, revision: revision)
        case .baseline: "audit baseline, no vendor policy"
        case .refused(let refusal): "nothing published, \(refusal.logDescription)"
        case .unchanged(let error): "kept active snapshot: \(error)"
        }
    }
}

public extension FilterPolicyLoader.UpdateOutcome {
    /// Identifiers, revisions and schema paths only; issuer-chosen identifiers make it `.private`.
    var logDescription: String {
        switch self {
        case .vendor(let identifier, let revision): FilterPolicyLoader.vendorLogDescription(identifier: identifier, revision: revision)
        case .unchanged: "unchanged"
        case .replayRefused(let active, let offered): "older revision \(offered) refused, revision \(active) stays active"
        case .resetToBaseline: "vendor policy removed, audit baseline"
        case .refused(let refusal): "every flow denied, \(refusal.logDescription)"
        }
    }
}

public extension FilterPolicyLoader.Refusal {
    /// Schema paths and revisions only, safe for `.public`.
    var logDescription: String {
        switch self {
        case .notData: "vendor policy is not data"
        case .invalid(let error): "vendor policy refused: \(error)"
        }
    }
}
