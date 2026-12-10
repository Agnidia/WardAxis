//
//  DNSPolicyStartup.swift
//
//  Created on 11.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisPolicy

/// The order in which a provider session takes its policy at start (ADR 0040).
///
/// Trust boundary: TB4, the stored document and the saved configuration, and TB2, the documents the
/// app sends. The order is the contract:
///
/// 1. The stored document, the last one the provider decided, starts the lifecycle. A damaged one
///    leaves every query blocked.
/// 2. The document of the saved configuration goes through the same loader, so a replayed or older
///    revision is refused and the stored policy stays in force.
/// 3. The session registers with the inbox, so a document is never applied to a session that has not
///    started: a call before it is answered `notRunning`.
/// 4. The saved configuration is read again and applied again. The app may have saved a newer
///    document, and sent it as a message, between step 2 and step 3: the message found no session
///    and was lost. The second read closes that window. The loader's replay refusal makes it
///    harmless when nothing changed.
///
/// A saved value that is not data is a refusal, never skipped: the stored document stays on disk
/// untouched and the loader blocks every query.
public struct DNSPolicyStartup: Sendable {
    /// What happened, in order, for the session's own log. Never carries the document.
    public enum Event: Sendable, Equatable {
        case stored(DNSPolicyLifecycle.StoredStart)
        /// The saved value was not data; `nil` when the lifecycle was already stopped.
        case configurationNotData(ProviderPolicyLoader.UpdateOutcome?)
        case registered
        case reloadedNotData(ProviderPolicyLoader.UpdateOutcome?)
    }
    
    private let lifecycle: DNSPolicyLifecycle
    private let store: DNSPolicyStore
    private let inbox: DNSPolicyInbox
    
    public init(lifecycle: DNSPolicyLifecycle, store: DNSPolicyStore, inbox: DNSPolicyInbox) {
        self.lifecycle = lifecycle
        self.store = store
        self.inbox = inbox
    }
    
    /// Runs the four steps and returns the registration, which the session clears at its stop.
    /// `apply` is the one function that applies a document, for the saved ones and for the inbox:
    /// the session counts and logs inside it. `reload` reads the saved configuration again.
    public func run(
        configured: ProviderPolicyDocument,
        reload: @Sendable () -> ProviderPolicyDocument,
        apply: @escaping @Sendable (Data) -> DNSPolicyApplyOutcome,
        report: @Sendable (Event) -> Void
    ) -> DNSPolicyInbox.Registration {
        report(.stored(lifecycle.start(from: store)))
        take(configured, apply: apply) { report(.configurationNotData($0)) }
        let registration = inbox.register(apply)
        report(.registered)
        take(reload(), apply: apply) { report(.reloadedNotData($0)) }
        return registration
    }
    
    private func take(
        _ document: ProviderPolicyDocument,
        apply: @Sendable (Data) -> DNSPolicyApplyOutcome,
        notData: (ProviderPolicyLoader.UpdateOutcome?) -> Void
    ) {
        switch document {
        case .document(let data):
            _ = apply(data)
        case .absent:
            // No policy saved: the audit baseline, and no stored file outlives it.
            _ = apply(Data())
        case .notData:
            notData(lifecycle.update(.notData))
        }
    }
}
