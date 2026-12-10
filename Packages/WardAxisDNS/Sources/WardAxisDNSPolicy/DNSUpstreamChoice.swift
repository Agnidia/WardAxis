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
    /// Try only these resolvers, in policy order, and never the addressed one. Not empty.
    case configured([DNSResolverEndpoint])
    /// There is no policy snapshot (deny-all, refused or stopped): contact no resolver.
    case none
    
    /// The endpoints to try, in order. An empty result means drop the query, never fall back to
    /// `addressed`: nothing for ``none``, and nothing for a configured list in which `configured`
    /// can turn no entry into an endpoint. A configured entry that cannot be used is skipped, never
    /// replaced by the addressed resolver.
    public func endpoints<Endpoint>(addressed: Endpoint, configured: (DNSResolverEndpoint) -> Endpoint?) -> [Endpoint] {
        switch self {
        case .addressed:
            [addressed]
        case .configured(let resolvers):
            resolvers.compactMap(configured)
        case .none:
            []
        }
    }
    
    /// As ``endpoints(addressed:configured:)`` for a provider that has no addressed resolver: the
    /// tunnel's queries are all addressed to its own DNS server, so ``addressed`` means the
    /// resolvers of the network instead, in `network`'s order. An empty `network` gives no
    /// endpoint, so the query is dropped and never sent to a resolver nobody chose.
    public func endpoints<Endpoint>(network: [Endpoint], configured: (DNSResolverEndpoint) -> Endpoint?) -> [Endpoint] {
        switch self {
        case .addressed:
            network
        case .configured(let resolvers):
            resolvers.compactMap(configured)
        case .none:
            []
        }
    }
    
    /// `true` when a flow pinned to `pinned` may carry this query. Only an equal choice may, so a
    /// policy update never moves an open connection; ``none`` contacts no resolver and shares nothing.
    public func canShare(_ pinned: DNSUpstreamChoice) -> Bool {
        self != .none && self == pinned
    }
}
