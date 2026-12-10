//
//  DNSNetworkResolversTests.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
import WardAxisPolicy
@testable import WardAxisDNS
@testable import WardAxisDNSPolicy

private func candidate(_ address: [UInt8], port: UInt16 = 53) -> DNSNetworkResolverCandidate {
    DNSNetworkResolverCandidate(address: address, port: port)
}

private func v6(_ groups: [UInt16]) -> [UInt8] {
    groups.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
}

private func endpoint(_ address: String, _ port: Int = 53) -> DNSResolverEndpoint {
    DNSResolverEndpoint(address: address, port: port)
}

private let cloudflare = candidate([1, 1, 1, 1])
private let quad9 = candidate([9, 9, 9, 9])
private let google = candidate([8, 8, 8, 8])
private let router = candidate([192, 168, 1, 1])
private let googleV6 = candidate(v6([0x2001, 0x4860, 0x4860, 0, 0, 0, 0, 0x8888]))

/// TB10: the network chooses these addresses (DHCP, router advertisements), so each is held to the bar of a policy resolver and none points back into the tunnel.
@Suite("DNS network resolvers")
struct DNSNetworkResolversTests {
    // MARK: - Selection
    
    @Test
    func `Usable addresses become endpoints in the reported order`() {
        let selected = DNSNetworkResolvers.select(from: [router, googleV6, cloudflare])
        
        #expect(selected == [endpoint("192.168.1.1"), endpoint("2001:4860:4860::8888"), endpoint("1.1.1.1")])
    }
    
    @Test
    func `The reported port is kept`() {
        let selected = DNSNetworkResolvers.select(from: [candidate([1, 1, 1, 1], port: 5353), candidate([9, 9, 9, 9], port: 853)])
        
        #expect(selected == [endpoint("1.1.1.1", 5353), endpoint("9.9.9.9", 853)])
    }
    
    @Test
    func `No candidate gives no endpoint`() {
        #expect(DNSNetworkResolvers.select(from: []).isEmpty)
    }
    
    @Test
    func `At most three are kept and the first three win`() {
        let selected = DNSNetworkResolvers.select(from: [cloudflare, quad9, google, router, googleV6])
        
        #expect(selected == [endpoint("1.1.1.1"), endpoint("9.9.9.9"), endpoint("8.8.8.8")])
        #expect(selected.count == DNSNetworkResolvers.maximumCount)
    }
    
    @Test
    func `The cap is not more than the tries one query makes`() {
        #expect(DNSNetworkResolvers.maximumCount <= DNSProxyLimits.maximumAttempts)
    }
    
    @Test
    func `A refused candidate does not use a slot`() {
        let loopback = candidate([127, 0, 0, 1])
        let selected = DNSNetworkResolvers.select(from: [loopback, loopback, loopback, cloudflare, quad9, google, router])
        
        #expect(selected == [endpoint("1.1.1.1"), endpoint("9.9.9.9"), endpoint("8.8.8.8")])
    }
    
    @Test
    func `A repeated endpoint is kept once, and the same address on another port is its own endpoint`() {
        let selected = DNSNetworkResolvers.select(from: [cloudflare, cloudflare, candidate([1, 1, 1, 1], port: 5353), quad9])
        
        #expect(selected == [endpoint("1.1.1.1"), endpoint("1.1.1.1", 5353), endpoint("9.9.9.9")])
    }
    
    // MARK: - Refusals
    
    @Test(arguments: [
        [198, 18, 0, 1], [198, 18, 0, 2]
    ] as [[UInt8]])
    func `The tunnel's own IPv4 addresses are refused`(address: [UInt8]) {
        #expect(DNSNetworkResolvers.select(from: [candidate(address)]).isEmpty)
        #expect(DNSNetworkResolvers.select(from: [candidate(address), cloudflare]) == [endpoint("1.1.1.1")])
    }
    
    @Test
    func `The tunnel's own IPv6 addresses are refused`() {
        for address in [DNSTunnelAddresses.standard.ipv6Interface, DNSTunnelAddresses.standard.ipv6Server] {
            #expect(DNSNetworkResolvers.select(from: [candidate(address)]).isEmpty)
        }
    }
    
    @Test
    func `A neighbour of the tunnel's addresses is not refused by the tunnel rule`() {
        #expect(DNSNetworkResolvers.select(from: [candidate([198, 18, 0, 3])]) == [endpoint("198.18.0.3")])
    }
    
    @Test
    func `The excluded addresses are the ones passed in`() {
        let other = DNSTunnelAddresses(
            ipv4Interface: [10, 9, 0, 1], ipv4Server: [10, 9, 0, 2],
            ipv6Interface: DNSTunnelAddresses.standard.ipv6Interface, ipv6Server: DNSTunnelAddresses.standard.ipv6Server,
            ipv4InterfaceText: "10.9.0.1", ipv4ServerText: "10.9.0.2",
            ipv6InterfaceText: DNSTunnelAddresses.standard.ipv6InterfaceText, ipv6ServerText: DNSTunnelAddresses.standard.ipv6ServerText
        )
        
        #expect(DNSNetworkResolvers.select(from: [candidate([10, 9, 0, 2]), cloudflare], excluding: other) == [endpoint("1.1.1.1")])
    }
    
    @Test(arguments: [
        [0, 0, 0, 0], [127, 0, 0, 1], [127, 1, 2, 3], [169, 254, 1, 1], [224, 0, 0, 251], [239, 255, 255, 250],
        [240, 0, 0, 1], [255, 255, 255, 255]
    ] as [[UInt8]])
    func `An unspecified, loopback, link-local, multicast or reserved IPv4 address is refused`(address: [UInt8]) {
        #expect(DNSNetworkResolvers.select(from: [candidate(address)]).isEmpty)
    }
    
    @Test(arguments: [
        [0, 0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0, 1], [0xFE80, 0, 0, 0, 0, 0, 0, 1], [0xFEBF, 0, 0, 0, 0, 0, 0, 1],
        [0xFF02, 0, 0, 0, 0, 0, 0, 1], [0xFF00, 0, 0, 0, 0, 0, 0, 0xFB]
    ] as [[UInt16]])
    func `An unspecified, loopback, link-local or multicast IPv6 address is refused`(groups: [UInt16]) {
        #expect(DNSNetworkResolvers.select(from: [candidate(v6(groups))]).isEmpty)
    }
    
    @Test
    func `An IPv4-mapped IPv6 address is refused, since an IPv4 resolver must be written as IPv4`() {
        let mapped = v6([0, 0, 0, 0, 0, 0xFFFF, 0x0101, 0x0101])
        
        #expect(DNSNetworkResolvers.select(from: [candidate(mapped)]).isEmpty)
    }
    
    @Test(arguments: [0, 1, 2, 3, 5, 8, 15, 17, 20, 32])
    func `An address of the wrong length is refused`(count: Int) {
        #expect(DNSNetworkResolvers.select(from: [candidate([UInt8](repeating: 9, count: count))]).isEmpty)
    }
    
    @Test
    func `Port zero is refused and the next candidate is used`() {
        #expect(DNSNetworkResolvers.select(from: [candidate([1, 1, 1, 1], port: 0), quad9]) == [endpoint("9.9.9.9")])
    }
    
    @Test
    func `Every selected endpoint passes the policy resolver rules`() {
        var hostile: [DNSNetworkResolverCandidate] = []
        for value in 0..<40 {
            let byte = UInt8(value)
            hostile.append(candidate([byte, byte &* 3, byte &* 7, byte &* 11], port: UInt16(value)))
        }
        hostile.append(candidate(v6([0x2001, 0xDB8, 0, 0, 0, 0, 0, 1])))
        hostile.append(candidate(v6([0xFD77, 0x6172, 0x6461, 1, 0, 0, 0, 2])))
        
        for chosen in DNSNetworkResolvers.select(from: hostile) {
            #expect(DNSResolverEndpoint(validating: chosen.address, port: chosen.port) == chosen)
            #expect(!DNSTunnelAddresses.standard.isTunnelAddress(text: chosen.address))
        }
    }
}
