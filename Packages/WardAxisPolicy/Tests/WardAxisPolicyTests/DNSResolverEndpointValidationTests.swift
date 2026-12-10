//
//  DNSResolverEndpointValidationTests.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
import WardAxisPolicy

/// TB10: a resolver the network hands the provider passes the same rules as one a policy names.
@Suite("DNS resolver endpoint validation")
struct DNSResolverEndpointValidationTests {
    @Test(arguments: [
        ("1.1.1.1", 53), ("8.8.4.4", 5353), ("192.168.1.1", 1), ("10.0.0.1", 65_535), ("198.18.0.2", 53),
        ("2606:4700:4700::1111", 53), ("2001:db8::1", 853), ("fd77:6172:6461:1::2", 53), ("::2", 53)
    ])
    func `A canonical public address with a valid port is accepted unchanged`(address: String, port: Int) {
        let endpoint = DNSResolverEndpoint(validating: address, port: port)
        
        #expect(endpoint == DNSResolverEndpoint(address: address, port: port))
    }
    
    @Test(arguments: [-1, 0, 65_536, 70_000, Int.max, Int.min])
    func `A port outside 1 to 65535 is refused`(port: Int) {
        #expect(DNSResolverEndpoint(validating: "1.1.1.1", port: port) == nil)
        #expect(DNSResolverEndpoint(validating: "2606:4700:4700::1111", port: port) == nil)
    }
    
    @Test(arguments: [
        "", " ", "1.1.1.1 ", " 1.1.1.1", "01.1.1.1", "1.1.1", "1.1.1.1.1", "256.1.1.1", "1.1.1.-1", "0x1.1.1.1", "1.1.1.1/32",
        "1.1.1.1:53", "example.com", "localhost", "dns.google", "-1.1.1.1", "1.1.1.1\n", "１.1.1.1"
    ])
    func `A non-canonical or non-literal IPv4 spelling is refused`(address: String) {
        #expect(DNSResolverEndpoint(validating: address, port: 53) == nil)
    }
    
    @Test(arguments: [
        "2001:DB8::1", "2001:0db8::1", "2001:db8:0:0:0:0:0:1", "2001:db8::0:1", "[2001:db8::1]", "[2001:db8::1]:53",
        "2001:db8::1%en0", "fe80::1%en0", "::ffff:1.1.1.1", "::ffff:101:101", "1:2:3:4:5:6:7:8:9", "1::2::3", "2001:db8::g", ":::"
    ])
    func `A non-canonical IPv6 spelling, a zone or a mapped address is refused`(address: String) {
        #expect(DNSResolverEndpoint(validating: address, port: 53) == nil)
    }
    
    @Test(arguments: [
        "0.0.0.0", "0.1.2.3", "127.0.0.1", "127.255.255.254", "169.254.0.1", "169.254.169.254", "224.0.0.1", "239.255.255.250",
        "240.0.0.1", "255.255.255.255"
    ])
    func `An unspecified, loopback, link-local, multicast or reserved IPv4 address is refused`(address: String) {
        #expect(DNSResolverEndpoint(validating: address, port: 53) == nil)
    }
    
    @Test(arguments: ["::", "::1", "fe80::1", "febf::1", "ff00::1", "ff02::1", "ff02::fb"])
    func `An unspecified, loopback, link-local or multicast IPv6 address is refused`(address: String) {
        #expect(DNSResolverEndpoint(validating: address, port: 53) == nil)
    }
    
    @Test
    func `The addresses next to a refused block are accepted`() {
        for address in ["1.0.0.0", "126.255.255.255", "128.0.0.1", "169.253.255.255", "169.255.0.0", "223.255.255.255", "fec0::1", "fe7f::1", "feff::1"] {
            #expect(DNSResolverEndpoint(validating: address, port: 53) != nil, "\(address)")
        }
    }
}
