//
//  DNSUpstreamChoice.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import WardAxisPolicy

/// Which resolver one query may be sent to, decided with its verdict on one policy snapshot.
///
/// Three states, so "the policy names none" and "there is no policy" cannot be told apart by
/// a missing value: the first keeps the application's resolver, the second must reach none.
public enum DNSUpstreamChoice: Sendable, Equatable {
    /// The policy names no resolver: use the one the application addressed.
    case addressed
    /// Send only to this resolver. Never fall back to the addressed one.
    case configured(DNSResolverEndpoint)
    /// There is no policy snapshot (deny-all, refused or stopped): contact no resolver.
    case none
    
    /// The endpoint to contact, or `nil` when there is none to contact: nothing for ``none``, and
    /// nothing for a configured resolver that `configured` cannot turn into an endpoint. A `nil`
    /// result means drop the query, never fall back to `addressed`.
    public func endpoint<Endpoint>(addressed: Endpoint, configured: (DNSResolverEndpoint) -> Endpoint?) -> Endpoint? {
        switch self {
        case .addressed:
            addressed
        case .configured(let resolver):
            configured(resolver)
        case .none:
            nil
        }
    }
    
    /// `true` when a flow pinned to `pinned` may carry this query. Only an equal choice may, so a
    /// policy update never moves an open connection; ``none`` contacts no resolver and shares nothing.
    public func canShare(_ pinned: DNSUpstreamChoice) -> Bool {
        self != .none && self == pinned
    }
}
