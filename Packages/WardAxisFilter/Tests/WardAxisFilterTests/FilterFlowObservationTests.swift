//
//  FilterFlowObservationTests.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisFilter
import WardAxisPolicy

private func flow(
    hostname: String? = nil,
    endpoint: FilterFlowObservation.RemoteEndpoint? = nil,
    protocol socketProtocol: Int32? = Int32(IPPROTO_TCP),
    direction: FilterFlowObservation.Direction? = .outbound,
    localPort: UInt16? = 50_123
) -> PolicyFlow {
    FilterFlowObservation(
        direction: direction,
        remoteHostname: hostname,
        remoteEndpoint: endpoint,
        localPort: localPort,
        socketProtocol: socketProtocol,
        auditToken: nil
    )
    .policyFlow(application: .unknown)
}

@Suite("Flow mapping")
struct FilterFlowObservationTests {
    @Test
    func `A resolved name and socket bytes map to host, address and port`() {
        let mapped = flow(hostname: "WWW.Example.TEST.", endpoint: .address(bytes: [192, 0, 2, 10], port: 443))
        
        #expect(mapped.host == .known(FlowHost(normalizing: "www.example.test")))
        #expect(mapped.address == .known(FlowAddress(ipv4: 0xC000020A)))
        #expect(mapped.transport == .known(.tcp))
        #expect(mapped.port == .known(FlowPort(443)))
    }
    
    @Test
    func `IPv6 socket bytes map to an IPv6 address`() {
        let bytes: [UInt8] = [0x20, 0x01, 0x0D, 0xB8] + [UInt8](repeating: 0, count: 11) + [1]
        let mapped = flow(endpoint: .address(bytes: bytes, port: 53), protocol: Int32(IPPROTO_UDP))
        
        #expect(mapped.address == .known(FlowAddress(bytes: bytes)))
        #expect(mapped.transport == .known(.udp))
    }
    
    @Test
    func `A socket with no name has no host, so host rules give no match`() {
        let mapped = flow(endpoint: .address(bytes: [192, 0, 2, 10], port: 443))
        
        #expect(mapped.host == .known(nil))
    }
    
    @Test
    func `An IP literal name is no host, and its text is the address`() {
        let mapped = flow(endpoint: .host("192.0.2.10", port: 443))
        
        #expect(mapped.host == .known(nil))
        #expect(mapped.address == .known(FlowAddress(ipv4: 0xC000020A)))
    }
    
    @Test(arguments: ["192.0.2.10.", "[2001:db8::1]."])
    func `An IP literal with one trailing dot keeps its address`(literal: String) {
        let mapped = flow(hostname: literal)
        
        #expect(mapped.host == .known(nil))
        #expect(mapped.address == FlowAddress.observed(reported: String(literal.dropLast())))
    }
    
    @Test
    func `An IP-literal endpoint gives the address even when a name was resolved`() {
        let mapped = flow(hostname: "www.example.test", endpoint: .host("192.0.2.10", port: 443))
        
        #expect(mapped.host == .known(FlowHost(normalizing: "www.example.test")))
        #expect(mapped.address == .known(FlowAddress(ipv4: 0xC000020A)))
    }
    
    @Test
    func `An outbound flow takes the remote port`() {
        let mapped = flow(endpoint: .address(bytes: [192, 0, 2, 10], port: 443), localPort: 50_123)
        
        #expect(mapped.port == .known(FlowPort(443)))
    }
    
    @Test
    func `An inbound flow takes the local port, the service the peer reached`() {
        // A peer at 192.0.2.10:51234 opens SSH to this Mac's port 22.
        let mapped = flow(endpoint: .address(bytes: [192, 0, 2, 10], port: 51_234), direction: .inbound, localPort: 22)
        
        #expect(mapped.port == .known(FlowPort(22)))
        #expect(mapped.address == .known(FlowAddress(ipv4: 0xC000020A)))
    }
    
    @Test
    func `An inbound flow without a local port, or an unreported direction, has an unknown port`() {
        let endpoint = FilterFlowObservation.RemoteEndpoint.address(bytes: [192, 0, 2, 10], port: 51_234)
        
        #expect(flow(endpoint: endpoint, direction: .inbound, localPort: nil).port == .unknown)
        #expect(flow(endpoint: endpoint, direction: nil).port == .unknown)
        // A transport without ports keeps no port in either direction.
        #expect(flow(endpoint: endpoint, protocol: Int32(IPPROTO_ICMP), direction: .inbound, localPort: nil).port == .known(nil))
    }
    
    @Test
    func `A name is never read as an address`() {
        let mapped = flow(endpoint: .host("www.example.test", port: 443))
        
        #expect(mapped.host == .known(FlowHost(normalizing: "www.example.test")))
        // Unknown, so a network deny still applies before the name resolves.
        #expect(mapped.address == .unknown)
    }
    
    @Test(arguments: [
        "bad host!",
        "",
        String(repeating: "a", count: 2000),
        "xn--zz.example.test",
    ])
    func `A malformed or oversize name is unknown`(name: String) {
        let mapped = flow(hostname: name, endpoint: .host(name, port: 443))
        
        #expect(mapped.host == .unknown)
        #expect(mapped.address == .unknown)
    }
    
    @Test(arguments: [0, 3, 5, 15, 17])
    func `Socket bytes of a bad length are unknown`(count: Int) {
        let mapped = flow(endpoint: .address(bytes: [UInt8](repeating: 1, count: count), port: 443))
        
        #expect(mapped.address == .unknown)
    }
    
    @Test
    func `A transport with no ports has no port`() {
        let mapped = flow(endpoint: .address(bytes: [192, 0, 2, 10], port: 0), protocol: Int32(IPPROTO_ICMP))
        
        #expect(mapped.transport == .known(nil))
        #expect(mapped.port == .known(nil))
    }
    
    @Test
    func `ICMPv6 has no transport and no port`() {
        let mapped = flow(endpoint: .address(bytes: [UInt8](repeating: 0, count: 15) + [1], port: 0), protocol: Int32(IPPROTO_ICMPV6))
        
        #expect(mapped.transport == .known(nil))
        #expect(mapped.port == .known(nil))
    }
    
    @Test(arguments: [0, 132, 255, -1])
    func `An unexpected protocol is unknown, so transport and port denies still apply`(socketProtocol: Int32) {
        let mapped = flow(endpoint: .address(bytes: [192, 0, 2, 10], port: 22), protocol: socketProtocol)
        
        #expect(mapped.transport == .unknown)
        #expect(mapped.port == .known(FlowPort(22)))
    }
    
    @Test
    func `Unreported protocol and endpoint are unknown`() {
        let mapped = flow(hostname: "www.example.test", protocol: nil)
        
        #expect(mapped.transport == .unknown)
        #expect(mapped.port == .unknown)
        #expect(mapped.address == .unknown)
    }
    
    @Test
    func `A socket with neither endpoint nor name has an unknown address`() {
        let mapped = flow()
        
        #expect(mapped.host == .known(nil))
        #expect(mapped.address == .unknown)
        #expect(mapped.port == .unknown)
    }
    
    @Test
    func `A flow that is not a socket flow is unknown in every field`() {
        let mapped = FilterFlowObservation.unreadable.policyFlow(application: .unknown)
        
        #expect(mapped == PolicyFlow())
        #expect(mapped.host == .unknown)
        #expect(mapped.address == .unknown)
    }
}
