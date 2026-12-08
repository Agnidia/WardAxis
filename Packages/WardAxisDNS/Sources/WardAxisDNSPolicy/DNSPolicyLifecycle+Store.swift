//
//  DNSPolicyLifecycle+Store.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisPolicy

/// The policy of a DNS proxy provider that the app sends and the provider keeps (ADR 0033 D6b).
public extension DNSPolicyLifecycle {
    /// What a start from the stored document did, for the start log.
    enum StoredStart: Sendable, Equatable {
        /// The document, or the audit baseline when no file exists, went through the loader.
        case loaded(ProviderPolicyLoader.Outcome)
        /// The file exists but cannot be taken: every query is blocked until the app sends a policy.
        case unreadable
    }
    
    /// What ``apply(_:persistingTo:)`` did: the reply for the app, and the loader's own outcome for
    /// the log. `update` is `nil` when the document never reached the loader.
    struct ApplyResult: Sendable, Equatable {
        public let outcome: DNSPolicyApplyOutcome
        public let update: ProviderPolicyLoader.UpdateOutcome?
    }
    
    /// Starts with the policy the provider stored, before any flow opens.
    ///
    /// No file is the audit baseline, as a first start is. A file that cannot be read, or that the
    /// loader refuses, leaves the store empty, so every query is blocked: a damaged file must never
    /// open the lookups.
    func start(from store: DNSPolicyStore) -> StoredStart {
        switch store.load() {
        case .none:
            return .loaded(start(.absent))
        case .document(let document):
            return .loaded(start(document))
        case .unreadable:
            startDenyingAll()
            return .unreadable
        }
    }
    
    /// Applies a document the app sent, and stores what a restart must enforce.
    ///
    /// Trust boundary: TB2. A document over the schema's size bound is refused before anything reads
    /// it. Empty data is "no policy": it returns the provider to the audit baseline and removes the
    /// stored file. Anything else goes through the same loader as a start document, so the bounds,
    /// the revision order and the replay refusal are the loader's.
    ///
    /// - A saved document is stored. An unchanged one is stored again when the file does not hold
    ///   those bytes, which repairs an earlier ``DNSPolicyApplyOutcome/notPersisted``.
    /// - A refused document blocks every query, and its bytes are stored too: the next start loads
    ///   them, the loader refuses them again, and the provider starts blocking, so a restart cannot
    ///   open the lookups the live provider blocks. When they cannot be stored, the file is emptied,
    ///   which also blocks at start, and the outcome stays ``DNSPolicyApplyOutcome/refused``.
    /// - A replayed document leaves the policy in force and stores nothing.
    ///
    /// When what a restart must enforce cannot be stored, the outcome is ``DNSPolicyApplyOutcome/notPersisted``
    /// and the live policy stays.
    func apply(_ document: Data, persistingTo store: DNSPolicyStore) -> ApplyResult {
        guard document.count <= DNSPolicyStore.maximumSize else {
            return ApplyResult(outcome: .tooLarge, update: nil)
        }
        guard let update = update(document.isEmpty ? .absent : .document(document)) else {
            return ApplyResult(outcome: .notRunning, update: nil)
        }
        do throws(DNSPolicyStore.Failure) {
            switch update {
            case .saved:
                try store.save(document)
            case .resetToBaseline:
                try store.remove()
            case .unchanged where document.isEmpty:
                // The baseline is in force; no file may outlive an empty apply.
                try store.remove()
            case .unchanged:
                if store.load() != .document(.document(document)) {
                    try store.save(document)
                }
            case .refused:
                // Non-empty by construction: empty data is "no policy" and is never refused.
                do throws(DNSPolicyStore.Failure) {
                    try store.save(document)
                } catch {
                    try store.truncate()
                }
            case .replayRefused:
                break
            }
        } catch {
            return ApplyResult(outcome: .notPersisted, update: update)
        }
        return ApplyResult(outcome: DNSPolicyApplyOutcome(update), update: update)
    }
}
