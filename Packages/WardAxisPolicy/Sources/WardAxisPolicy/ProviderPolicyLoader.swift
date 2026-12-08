//
//  ProviderPolicyLoader.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// Keys of a provider's saved configuration, shared by the app that saves it and the
/// provider that reads it: the content filter's `vendorConfiguration` (ADR 0026 D2,
/// ADR 0027 D2) and the DNS proxy's `providerConfiguration` (ADR 0033).
public enum ProviderPolicyConfiguration {
    /// A `SecurityPolicy` document as `SchemaCodec` encodes it, as `Data`.
    public static let policyKey = "policy"
    
    /// The one writer: the dictionary the app saves for `document`, or `nil` when there is
    /// none. It holds ``policyKey`` and no other key, which ``ProviderPolicyDocument`` reads back.
    public static func dictionary(for document: Data?) -> [String: Any]? {
        document.map { [policyKey: $0] }
    }
}

/// What a provider's saved configuration holds under ``ProviderPolicyConfiguration/policyKey``.
///
/// Trust boundary: TB4. This is the one reader of the untyped configuration dictionary, so
/// a provider decides on a typed value and the dictionary never travels further. A value
/// that is not `Data` is kept as ``notData``, never coerced: the loader refuses it.
public enum ProviderPolicyDocument: Sendable, Equatable {
    /// No document is saved.
    case absent
    /// The bytes of a saved document; not yet decoded or validated.
    case document(Data)
    /// The key holds a value of another type, `NSNull` included.
    case notData
    
    public init(providerConfiguration: [String: Any]?) {
        switch providerConfiguration?[ProviderPolicyConfiguration.policyKey] {
        case nil:
            self = .absent
        case let document as Data:
            self = .document(document)
        default:
            self = .notData
        }
    }
    
    /// The saved bytes; `nil` when absent or not data.
    public var data: Data? {
        if case .document(let document) = self {
            document
        } else {
            nil
        }
    }
}

/// Publishes the start policy a provider begins with (ADR 0027 D2).
///
/// Trust boundary: TB4. The document still passes the bounded decode and snapshot validation. An
/// absent document starts ``baseline`` (audit, allows all), so enabling a provider before any policy
/// never cuts the network. A refused document publishes nothing: the empty store denies every flow.
public enum ProviderPolicyLoader {
    /// What ``load(_:into:)`` published, for the start log.
    public enum Outcome: Sendable, Equatable {
        /// The saved document was published. The identifier is issuer-chosen, so log it `.private`.
        case saved(identifier: String, revision: Int64)
        /// No document was saved.
        case baseline
        /// A document was saved and refused; nothing was published.
        case refused(Refusal)
        /// The store already held a snapshot, which stays active.
        case unchanged(PolicyPublishError)
    }
    
    /// Holds schema paths and revisions only, so it is safe to log with `privacy: .public`.
    public enum Refusal: Sendable, Equatable {
        /// The saved configuration holds the policy key with a value that is not `Data`.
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
    
    /// Publishes the start policy into `store`. Call it once per provider start, on a fresh
    /// store and before the provider receives flows: on a store that already holds a
    /// snapshot, an absent or stale document leaves that snapshot active (``Outcome/unchanged(_:)``).
    @discardableResult
    public static func load(_ document: ProviderPolicyDocument, into store: PolicySnapshotStore) -> Outcome {
        switch document {
        case .absent:
            do {
                try store.publish(baseline)
                return .baseline
            } catch {
                return .unchanged(error)
            }
        case .document(let bytes):
            do {
                let (identifier, revision) = try publishSaved(bytes, into: store)
                return .saved(identifier: identifier, revision: revision)
            } catch .stale(let active, let offered) {
                return .unchanged(.stale(activeRevision: active, offeredRevision: offered))
            } catch {
                return .refused(.invalid(error))
            }
        case .notData:
            return .refused(.notData)
        }
    }
    
    /// What ``update(_:into:)`` did to a running store (ADR 0028).
    public enum UpdateOutcome: Sendable, Equatable {
        /// A newer document was published. The identifier is issuer-chosen, so log it `.private`.
        case saved(identifier: String, revision: Int64)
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
    ///
    /// While the audit baseline is active, a document is decided as a first load, with no revision
    /// floor: the baseline has the lowest valid revision, so without this a first document of that
    /// revision would read as a repeat of the baseline and nothing would be enforced.
    public static func update(_ document: ProviderPolicyDocument, into store: PolicySnapshotStore) -> UpdateOutcome {
        switch document {
        case .absent:
            return isBaseline(store.current) ? .unchanged : .resetToBaseline
        case .document(let bytes):
            do {
                let (identifier, revision) = try publishSaved(bytes, into: store, replacingBaseline: isBaseline(store.current))
                return .saved(identifier: identifier, revision: revision)
            } catch .stale(let active, let offered) {
                // The same revision comes back with every save that changes another field,
                // such as the enabled flag. A changed document must carry a newer revision.
                return active == offered ? .unchanged : .replayRefused(activeRevision: active, offeredRevision: offered)
            } catch {
                return .refused(.invalid(error))
            }
        case .notData:
            return .refused(.notData)
        }
    }
    
    public static func isBaseline(_ snapshot: PolicySnapshot?) -> Bool {
        snapshot?.identifier == baseline.identifier && snapshot?.revision == baseline.revision
    }
    
    private static func publishSaved(
        _ document: Data,
        into store: PolicySnapshotStore,
        replacingBaseline: Bool = false
    ) throws(PolicyPublishError) -> (identifier: String, revision: Int64) {
        let policy: SecurityPolicy
        do {
            policy = try SchemaCodec.decode(SecurityPolicy.self, from: document)
        } catch {
            throw .invalid(error)
        }
        let snapshot: PolicySnapshot = if replacingBaseline {
            try store.publishReplacingBaseline(policy)
        } else {
            try store.publish(policy)
        }
        return (snapshot.identifier, snapshot.revision)
    }
    
    /// The issuer-chosen identifier makes the line `.private`.
    fileprivate static func savedLogDescription(identifier: String, revision: Int64) -> String {
        "saved policy \(identifier) revision \(revision)"
    }
}

public extension ProviderPolicyLoader.Outcome {
    /// Identifiers, revisions and schema paths only; issuer-chosen identifiers make it `.private`.
    var logDescription: String {
        switch self {
        case .saved(let identifier, let revision): ProviderPolicyLoader.savedLogDescription(identifier: identifier, revision: revision)
        case .baseline: "audit baseline, no saved policy"
        case .refused(let refusal): "nothing published, \(refusal.logDescription)"
        case .unchanged(let error): "kept active snapshot: \(error)"
        }
    }
}

public extension ProviderPolicyLoader.UpdateOutcome {
    /// Identifiers, revisions and schema paths only; issuer-chosen identifiers make it `.private`.
    var logDescription: String {
        switch self {
        case .saved(let identifier, let revision): ProviderPolicyLoader.savedLogDescription(identifier: identifier, revision: revision)
        case .unchanged: "unchanged"
        case .replayRefused(let active, let offered): "older revision \(offered) refused, revision \(active) stays active"
        case .resetToBaseline: "saved policy removed, audit baseline"
        case .refused(let refusal): "every flow denied, \(refusal.logDescription)"
        }
    }
}

public extension ProviderPolicyLoader.Refusal {
    /// Schema paths and revisions only, safe for `.public`.
    var logDescription: String {
        switch self {
        case .notData: "saved policy is not data"
        case .invalid(let error): "saved policy refused: \(error)"
        }
    }
}
