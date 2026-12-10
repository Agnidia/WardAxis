//
//  DNSUpstreamChoiceTests.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisDNS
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
    @Test
    func `Every resolver a policy may list gets a try`() {
        // A longer list would let the issuer name a resolver that no query can ever reach.
        #expect(PolicyLimits.maximumDNSResolvers <= DNSProxyLimits.maximumAttempts)
    }
    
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
    func `An enforcing policy names all its resolvers in order`() throws {
        let enforcing = policy([denyHost("blocked.wardaxis.test")], dnsResolvers: [primary, other])
        
        #expect(try decision(enforcing).upstreamChoice == .configured([primary, other]))
    }
    
    @Test
    func `An audit policy keeps the addressed resolver, since it never changes traffic`() throws {
        let auditing = policy([denyHost("blocked.wardaxis.test")], mode: .audit, dnsResolvers: [primary])
        
        #expect(try decision(auditing).upstreamChoice == .addressed)
    }
    
    @Test
    func `An audit policy keeps the addressed resolver however many it lists`() throws {
        let auditing = policy([denyHost("blocked.wardaxis.test")], mode: .audit, dnsResolvers: [primary, other])
        
        #expect(try decision(auditing).upstreamChoice == .addressed)
    }
    
    @Test
    func `A policy that lists the same resolvers in another order is another choice`() throws {
        let forward = policy([denyHost("blocked.wardaxis.test")], dnsResolvers: [primary, other])
        let reverse = policy([denyHost("blocked.wardaxis.test")], dnsResolvers: [other, primary])
        
        #expect(try decision(forward).upstreamChoice == .configured([primary, other]))
        #expect(try decision(reverse).upstreamChoice == .configured([other, primary]))
        #expect(try decision(forward).upstreamChoice != decision(reverse).upstreamChoice)
    }
    
    @Test
    func `A default-deny policy still names its resolver`() throws {
        let denying = policy([], defaultAction: .deny, dnsResolvers: [primary])
        
        #expect(try decision(denying).upstreamChoice == .configured([primary]))
    }
    
    // MARK: - Endpoint
    
    @Test
    func `The addressed choice gives the addressed endpoint and never asks for a conversion`() {
        var asked = false
        let endpoints = DNSUpstreamChoice.addressed.endpoints(addressed: Endpoint(text: "addressed")) { _ in
            asked = true
            return nil
        }
        
        #expect(endpoints == [Endpoint(text: "addressed")])
        #expect(!asked)
    }
    
    @Test
    func `A configured choice gives the converted resolvers in order, never the addressed one`() {
        let endpoints = DNSUpstreamChoice.configured([primary, other]).endpoints(addressed: Endpoint(text: "addressed"), configured: convert)
        
        #expect(endpoints == [Endpoint(text: "1.1.1.1:53"), Endpoint(text: "9.9.9.9:53")])
    }
    
    @Test
    func `A configured resolver that cannot be converted is skipped`() {
        let endpoints = DNSUpstreamChoice.configured([primary, other]).endpoints(addressed: Endpoint(text: "addressed")) { resolver in
            resolver == primary ? nil : convert(resolver)
        }
        
        #expect(endpoints == [Endpoint(text: "9.9.9.9:53")])
    }
    
    @Test
    func `A configured list with no usable resolver gives nothing, so the query is dropped and not redirected`() {
        let endpoints = DNSUpstreamChoice.configured([primary]).endpoints(addressed: Endpoint(text: "addressed")) { _ in nil }
        
        #expect(endpoints.isEmpty)
    }
    
    @Test
    func `Unusable entries between usable ones are skipped and the order is kept`() {
        let endpoints = DNSUpstreamChoice.configured([primary, other, otherPort]).endpoints(addressed: Endpoint(text: "addressed")) { resolver in
            resolver == other ? nil : convert(resolver)
        }
        
        #expect(endpoints == [Endpoint(text: "1.1.1.1:53"), Endpoint(text: "1.1.1.1:5353")])
    }
    
    @Test
    func `A configured list in which every entry is unusable gives nothing, never the addressed endpoint`() {
        let endpoints = DNSUpstreamChoice.configured([primary, other, otherPort]).endpoints(addressed: Endpoint(text: "addressed")) { _ in nil }
        
        #expect(endpoints.isEmpty)
    }
    
    @Test
    func `A configured list that is empty gives nothing, never the addressed endpoint`() {
        let endpoints = DNSUpstreamChoice.configured([]).endpoints(addressed: Endpoint(text: "addressed")) { _ in Endpoint(text: "configured") }
        
        #expect(endpoints.isEmpty)
    }
    
    @Test
    func `No choice gives nothing and never asks for a conversion`() {
        var asked = false
        let endpoints = DNSUpstreamChoice.none.endpoints(addressed: Endpoint(text: "addressed")) { _ in
            asked = true
            return Endpoint(text: "configured")
        }
        
        #expect(endpoints.isEmpty)
        #expect(!asked)
    }
    
    // MARK: - Endpoint for a provider with network resolvers
    
    private static let networkEndpoints = [Endpoint(text: "network-1"), Endpoint(text: "network-2")]
    
    @Test
    func `The addressed choice gives the network resolvers in their order and never asks for a conversion`() {
        var asked = false
        let endpoints = DNSUpstreamChoice.addressed.endpoints(network: Self.networkEndpoints) { _ in
            asked = true
            return nil
        }
        
        #expect(endpoints == Self.networkEndpoints)
        #expect(!asked)
    }
    
    @Test
    func `The addressed choice with no network resolver gives nothing, so the query is dropped`() {
        let endpoints = DNSUpstreamChoice.addressed.endpoints(network: [Endpoint]()) { _ in Endpoint(text: "configured") }
        
        #expect(endpoints.isEmpty)
    }
    
    @Test
    func `A configured choice gives its own resolvers and never the network ones`() {
        let endpoints = DNSUpstreamChoice.configured([primary, other]).endpoints(network: Self.networkEndpoints, configured: convert)
        
        #expect(endpoints == [Endpoint(text: "1.1.1.1:53"), Endpoint(text: "9.9.9.9:53")])
    }
    
    @Test
    func `A configured resolver that cannot be converted is skipped and not replaced by a network one`() {
        let skipFirst = DNSUpstreamChoice.configured([primary, other]).endpoints(network: Self.networkEndpoints) { resolver in
            resolver == primary ? nil : convert(resolver)
        }
        let skipAll = DNSUpstreamChoice.configured([primary, other]).endpoints(network: Self.networkEndpoints) { _ in nil }
        
        #expect(skipFirst == [Endpoint(text: "9.9.9.9:53")])
        #expect(skipAll.isEmpty)
    }
    
    @Test
    func `No choice gives no network resolver and never asks for a conversion`() {
        var asked = false
        let endpoints = DNSUpstreamChoice.none.endpoints(network: Self.networkEndpoints) { _ in
            asked = true
            return Endpoint(text: "configured")
        }
        
        #expect(endpoints.isEmpty)
        #expect(!asked)
    }
    
    @Test
    func `An audit policy with a resolver list still takes the network resolvers`() throws {
        let auditing = policy([denyHost("blocked.wardaxis.test")], mode: .audit, dnsResolvers: [primary])
        let choice = try decision(auditing).upstreamChoice
        
        #expect(choice.endpoints(network: Self.networkEndpoints, configured: convert) == Self.networkEndpoints)
    }
    
    // MARK: - Pinned flow
    
    @Test(arguments: [
        DNSUpstreamChoice.addressed,
        .configured([primary]),
        .configured([primary, other])
    ])
    func `An equal choice shares the pinned flow`(choice: DNSUpstreamChoice) {
        #expect(choice.canShare(choice))
    }
    
    @Test(arguments: [
        (DNSUpstreamChoice.addressed, DNSUpstreamChoice.configured([primary])),
        (.configured([primary]), .addressed),
        (.configured([primary]), .configured([other])),
        (.configured([primary]), .configured([otherPort])),
        (.configured([primary, other]), .configured([primary])),
        (.configured([primary]), .configured([primary, other])),
        (.configured([other, primary]), .configured([primary, other])),
        (.configured([primary, other]), .configured([primary, otherPort])),
        (.none, .addressed),
        (.addressed, .none),
        (.configured([primary]), .none)
    ])
    func `A different choice cannot share the pinned flow`(choice: DNSUpstreamChoice, pinned: DNSUpstreamChoice) {
        #expect(!choice.canShare(pinned))
    }
    
    @Test
    func `No choice shares nothing, not even with itself`() {
        #expect(!DNSUpstreamChoice.none.canShare(.none))
    }
}
