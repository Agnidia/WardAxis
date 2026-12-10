//
//  TunnelResolverList.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Network
import WardAxisDNSPolicy
import WardAxisPolicy

/// Where a query was sent, as far as a cached answer depends on it.
struct TunnelResolver: Hashable, Sendable {
    /// `nil` when no resolver could be used; nothing is cached under it.
    let endpoint: NWEndpoint?
    let epoch: UInt64
}

/// The cache and the order around it for one tunnel session.
typealias TunnelAnswers = DNSAnswerPath<TunnelResolver>
