//
//  DNSUpstreamChoiceTests.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisPolicy
@testable import WardAxisDNSPolicy

private let primary = DNSResolverEndpoint(address: "1.1.1.1", port: 53)
private let other = DNSResolverEndpoint(address: "9.9.9.9", port: 53)
private let otherPort = DNSResolverEndpoint(address: "1.1.1.1", port: 5353)

/// A stand-in for an endpoint type: a resolver the caller can or cannot convert.
private struct Endpoint: Equatable {
    let text: String
}

private func convert(_ resolver: DNSResolverEndpoint) -> Endpoint? {
    Endpoint(text: "\(resolver.address):\(resolver.port)")
}

private func decision(_ policy: SecurityPolicy?) throws -> DNSQueryDecision {
    guard let policy else {
        return DNSQueryDecision(decider: DNSQueryDecider(), application: .unknown)
    }
    return try DNSQueryDecision(decider: decider(policy), application: .unknown)
}

/// TB10: the resolver a query reaches is chosen from the snapshot that decided it. A missing snapshot must contact none.
@Suite("DNS upstream choice")
struct DNSUpstreamChoiceTests {
    // MARK: - Choice from a decision
    
    @Test
    func `No snapshot contacts no resolver`() throws {
        #expect(try decision(nil).upstreamChoice == .none)
    }
    
    @Test
    func `A policy that names no resolver keeps the addressed one`() throws {
        #expect(try decision(policy([denyHost("blocked.wardaxis.test")])).upstreamChoice == .addressed)
    }
    
    @Test
    func `An enforcing policy sends to its first resolver only`() throws {
        let enforcing = policy([denyHost("blocked.wardaxis.test")], dnsResolvers: [primary, other])
        
        #expect(try decision(enforcing).upstreamChoice == .configured(primary))
    }
    
    @Test
    func `An audit policy keeps the addressed resolver, since it never changes traffic`() throws {
        let auditing = policy([denyHost("blocked.wardaxis.test")], mode: .audit, dnsResolvers: [primary])
        
        #expect(try decision(auditing).upstreamChoice == .addressed)
    }
    
    @Test
    func `A default-deny policy still names its resolver`() throws {
        let denying = policy([], defaultAction: .deny, dnsResolvers: [primary])
        
        #expect(try decision(denying).upstreamChoice == .configured(primary))
    }
    
    // MARK: - Endpoint
    
    @Test
    func `The addressed choice gives the addressed endpoint and never asks for a conversion`() {
        var asked = false
        let endpoint = DNSUpstreamChoice.addressed.endpoint(addressed: Endpoint(text: "addressed")) { _ in
            asked = true
            return nil
        }
        
        #expect(endpoint == Endpoint(text: "addressed"))
        #expect(!asked)
    }
    
    @Test
    func `A configured choice gives the converted resolver, never the addressed one`() {
        let endpoint = DNSUpstreamChoice.configured(primary).endpoint(addressed: Endpoint(text: "addressed"), configured: convert)
        
        #expect(endpoint == Endpoint(text: "1.1.1.1:53"))
    }
    
    @Test
    func `A configured resolver that cannot be converted gives nothing, so the query is dropped and not redirected`() {
        let endpoint = DNSUpstreamChoice.configured(primary).endpoint(addressed: Endpoint(text: "addressed")) { _ in nil }
        
        #expect(endpoint == nil)
    }
    
    @Test
    func `No choice gives nothing and never asks for a conversion`() {
        var asked = false
        let endpoint = DNSUpstreamChoice.none.endpoint(addressed: Endpoint(text: "addressed")) { _ in
            asked = true
            return Endpoint(text: "configured")
        }
        
        #expect(endpoint == nil)
        #expect(!asked)
    }
    
    // MARK: - Pinned flow
    
    @Test(arguments: [
        DNSUpstreamChoice.addressed,
        .configured(primary)
    ])
    func `An equal choice shares the pinned flow`(choice: DNSUpstreamChoice) {
        #expect(choice.canShare(choice))
    }
    
    @Test(arguments: [
        (DNSUpstreamChoice.addressed, DNSUpstreamChoice.configured(primary)),
        (.configured(primary), .addressed),
        (.configured(primary), .configured(other)),
        (.configured(primary), .configured(otherPort)),
        (.none, .addressed),
        (.addressed, .none),
        (.configured(primary), .none)
    ])
    func `A different choice cannot share the pinned flow`(choice: DNSUpstreamChoice, pinned: DNSUpstreamChoice) {
        #expect(!choice.canShare(pinned))
    }
    
    @Test
    func `No choice shares nothing, not even with itself`() {
        #expect(!DNSUpstreamChoice.none.canShare(.none))
    }
}
