//
//  DNSPolicyGate.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisFilter

/// What the relays ask about one query: who sent it, then what policy says.
///
/// Trust boundary: TB10. `WardAxisDNSPolicy` takes a resolved application and links no
/// platform code (ADR 0033 D3), so this extension resolves the audit token of the flow with
/// the resolver the content filter uses. A missing or malformed token is an unknown
/// application, never a match (ADR 0016 D3).
///
/// One gate belongs to one provider instance, so the identity cache dies with the session.
struct DNSPolicyGate: Sendable {
    let lifecycle: DNSPolicyLifecycle
    let identities: AuditTokenIdentityResolver
    
    /// The policy for one query, with the sending application resolved once. `nil` when the
    /// provider is not running; the caller drops the query.
    func decision(auditToken: Data?) -> DNSQueryDecision? {
        lifecycle.decision(for: identities.application(auditToken: auditToken))
    }
}
