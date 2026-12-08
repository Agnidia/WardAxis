//
//  DNSResolverPolicyTests.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicy

private let resolversPath = "$.body.dnsResolvers"

private func entry(_ address: String, _ port: Int = 53) -> String {
    "{\"address\":\"\(address)\",\"port\":\(port)}"
}

/// A valid policy document whose `dnsResolvers` is the raw JSON `resolvers`, so a test can write
/// what no encoder would: a null, a wrong type, a missing or unknown field.
private func document(resolvers: String?, padding: Int = 0) -> Data {
    let member = resolvers.map { ",\"dnsResolvers\":\($0)" } ?? ""
    let blank = String(repeating: " ", count: padding)
    return Data("""
    {"schema":"wardaxis.security-policy","schemaVersion":1,"body":{"identifier":"p","revision":3,"mode":"enforce",\
    "defaultAction":"allow","rules":[]\(member)}}\(blank)
    """.utf8)
}

private func list(_ entries: String...) -> String {
    "[\(entries.joined(separator: ","))]"
}

private func decoded(_ resolvers: String) throws -> [DNSResolverEndpoint]? {
    try SchemaCodec.decode(SecurityPolicy.self, from: document(resolvers: resolvers)).dnsResolvers
}

private func invalid(_ path: String, _ reason: SchemaViolation.Reason) -> SchemaError {
    .invalid(SchemaViolation(path: path, reason: reason))
}

/// TB4: the upstream resolver is part of the saved policy, so a malformed or degenerate one refuses the whole document (ADR 0036 D2).
@Suite("DNS resolver policy")
struct DNSResolverPolicyTests {
    // MARK: - Valid documents
    
    @Test
    func `An IPv4 and an IPv6 resolver decode in the written order`() throws {
        let parsed = try decoded(list(entry("1.1.1.1"), entry("2606:4700:4700::1111", 5353)))
        let resolvers = try #require(parsed)
        
        #expect(resolvers == [
            DNSResolverEndpoint(address: "1.1.1.1", port: 53),
            DNSResolverEndpoint(address: "2606:4700:4700::1111", port: 5353)
        ])
    }
    
    @Test
    func `The fixture policy carries its resolvers`() throws {
        let policy = try SchemaCodec.decode(SecurityPolicy.self, from: Fixture.data("policy-dns-resolvers.v1"))
        
        #expect(policy.dnsResolvers == [
            DNSResolverEndpoint(address: "9.9.9.9", port: 53),
            DNSResolverEndpoint(address: "2620:fe::fe", port: 53)
        ])
        #expect(try SchemaCodec.decode(SecurityPolicy.self, from: SchemaCodec.encode(policy)) == policy)
    }
    
    @Test
    func `The most resolvers a policy may list are accepted`() throws {
        let entries = (1...PolicyLimits.maximumDNSResolvers).map { entry("192.0.2.\($0)") }
        
        #expect(try decoded("[\(entries.joined(separator: ","))]")?.count == PolicyLimits.maximumDNSResolvers)
        #expect(PolicyLimits.maximumDNSResolvers == 4)
    }
    
    @Test(arguments: ["10.0.0.53", "192.168.1.1", "172.16.0.1", "fd00::53", "fc00::1"])
    func `A private resolver is allowed, since a local network resolver can answer`(address: String) throws {
        #expect(try decoded(list(entry(address)))?.map(\.address) == [address])
    }
    
    @Test(arguments: [
        "1.0.0.0", "126.255.255.255", "128.0.0.1", "169.253.255.255", "169.255.0.1", "223.255.255.255",
        "::2", "100::1", "fe00::1", "fe7f::1", "fec0::1", "feff::1"
    ])
    func `An address next to a reserved range is allowed`(address: String) throws {
        #expect(try decoded(list(entry(address)))?.map(\.address) == [address])
    }
    
    @Test(arguments: [1, 53, 853, 65_535])
    func `A port within 1 to 65535 is allowed`(port: Int) throws {
        #expect(try decoded(list(entry("1.1.1.1", port)))?.map(\.port) == [port])
    }
    
    @Test
    func `One address on two ports is two resolvers, not a duplicate`() throws {
        #expect(try decoded(list(entry("1.1.1.1", 53), entry("1.1.1.1", 5353)))?.count == 2)
    }
    
    @Test
    func `A policy that carries resolvers survives encode and decode unchanged`() throws {
        let policy = SecurityPolicy(
            identifier: "p",
            revision: 3,
            mode: .enforce,
            defaultAction: .allow,
            rules: [],
            dnsResolvers: [DNSResolverEndpoint(address: "2001:db8::53", port: 5353), DNSResolverEndpoint(address: "192.0.2.1", port: 53)]
        )
        
        let encoded = try SchemaCodec.encode(policy)
        
        #expect(try SchemaCodec.decode(SecurityPolicy.self, from: encoded) == policy)
    }
    
    @Test
    func `An absent list stays absent and the encoded policy omits the key`() throws {
        let decoded = try SchemaCodec.decode(SecurityPolicy.self, from: document(resolvers: nil))
        
        #expect(decoded.dnsResolvers == nil)
        let json = try #require(String(data: SchemaCodec.encode(decoded), encoding: .utf8))
        #expect(!json.contains("dnsResolvers"))
        #expect(try SchemaCodec.decode(SecurityPolicy.self, from: Fixture.data("policy.v1")).dnsResolvers == nil)
    }
    
    @Test
    func `A policy with a refused resolver cannot be written either`() {
        let policy = SecurityPolicy(
            identifier: "p",
            revision: 3,
            mode: .enforce,
            defaultAction: .allow,
            rules: [],
            dnsResolvers: [DNSResolverEndpoint(address: "resolver.example.com", port: 53)]
        )
        
        #expect(throws: invalid("\(resolversPath)[0].address", .malformedAddress)) {
            try SchemaCodec.encode(policy)
        }
    }
    
    // MARK: - Address
    
    @Test(arguments: [
        "resolver.example.com",
        "localhost",
        "",
        " 1.1.1.1",
        "1.1.1.1 ",
        "1.1.1.1:53",
        "1.1.1.1/32",
        "1.1.1.1\\n",
        "1.1.1.1\\u0000",
        "01.1.1.1",
        "1.1.1.01",
        "0x01.1.1.1",
        "0177.0.0.1",
        "1.1.1",
        "1.1.1.1.1",
        "1.1.1.256",
        "2130706433",
        "-1.1.1.1",
        "fe80::1%en0",
        "[::1]",
        "::1/128",
        "::ffff:1.2.3.4",
        "::ffff:102:304",
        "::FFFF:102:304",
        "64:ff9b::1.2.3.4",
        "2001:DB8::1",
        "2001:0db8::1",
        "2001:db8:0:0:0:0:0:1",
        "2001:db8::0:1",
        "1:2:3:4:5:6:7:8:9",
        "::g"
    ])
    func `An address that is not one canonical IP literal is refused`(address: String) {
        #expect(throws: invalid("\(resolversPath)[0].address", .malformedAddress)) {
            try decoded(list(entry(address)))
        }
    }
    
    @Test(arguments: [
        "0.0.0.0", "0.1.2.3", "0.255.255.255", "::",
        "127.0.0.1", "127.0.0.53", "127.255.255.255", "::1",
        "169.254.0.0", "169.254.1.1", "169.254.255.255", "fe80::", "fe80::1", "febf::1", "febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff",
        "224.0.0.0", "224.0.0.1", "239.255.255.255", "ff00::", "ff02::1", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff",
        "240.0.0.0", "240.0.0.1", "255.255.255.254", "255.255.255.255"
    ])
    func `An address that no server can answer or that is not safe to reach is refused`(address: String) {
        #expect(throws: invalid("\(resolversPath)[0].address", .outOfRange)) {
            try decoded(list(entry(address)))
        }
    }
    
    @Test
    func `An address of a hostile length is refused without being read as an address`() {
        let long = String(repeating: "1", count: 20_000)
        
        #expect(throws: invalid("\(resolversPath)[0].address", .malformedAddress)) {
            try decoded(list(entry(long)))
        }
    }
    
    // MARK: - Port
    
    @Test(arguments: [0, -1, 65_536, 4_294_967_349, Int.max, Int.min])
    func `A port outside 1 to 65535 is refused, never truncated to a valid one`(port: Int) {
        #expect(throws: invalid("\(resolversPath)[0].port", .outOfRange)) {
            try decoded(list(entry("1.1.1.1", port)))
        }
    }
    
    @Test
    func `An address is checked before its port, so a bad address is never masked`() {
        #expect(throws: invalid("\(resolversPath)[0].address", .malformedAddress)) {
            try decoded(list(entry("resolver.example.com", 0)))
        }
        #expect(throws: invalid("\(resolversPath)[0].address", .outOfRange)) {
            try decoded(list(entry("0.0.0.0", 0)))
        }
    }
    
    // MARK: - List
    
    @Test
    func `An empty list is refused, since absence is the only way to say no resolver`() {
        #expect(throws: invalid(resolversPath, .missingRequired)) {
            try decoded("[]")
        }
    }
    
    @Test
    func `More than four resolvers are refused`() {
        let entries = (1...5).map { entry("192.0.2.\($0)") }
        
        #expect(throws: invalid(resolversPath, .tooMany)) {
            try decoded("[\(entries.joined(separator: ","))]")
        }
    }
    
    @Test
    func `A document within the size bound that lists a thousand resolvers is refused as too many`() {
        let entries = (0..<1000).map { entry("10.0.\($0 / 250).\($0 % 250 + 1)") }
        let data = document(resolvers: "[\(entries.joined(separator: ","))]")
        
        #expect(data.count < SchemaLimits.maximumDocumentSize)
        #expect(throws: invalid(resolversPath, .tooMany)) {
            try SchemaCodec.decode(SecurityPolicy.self, from: data)
        }
    }
    
    @Test
    func `A duplicate address and port is refused at the later index`() {
        #expect(throws: invalid("\(resolversPath)[1]", .duplicate)) {
            try decoded(list(entry("1.1.1.1"), entry("1.1.1.1")))
        }
        #expect(throws: invalid("\(resolversPath)[2]", .duplicate)) {
            try decoded(list(entry("1.1.1.1"), entry("2001:db8::53", 53), entry("1.1.1.1")))
        }
    }
    
    @Test
    func `The first bad entry is the one reported, at its own index`() {
        #expect(throws: invalid("\(resolversPath)[2].port", .outOfRange)) {
            try decoded(list(entry("1.1.1.1"), entry("2001:db8::53"), entry("8.8.8.8", 0), entry("resolver.example.com")))
        }
    }
    
    // MARK: - Shape
    
    @Test(arguments: [
        ("[{\"address\":\"1.1.1.1\"}]", "$.body.dnsResolvers[0].port"),
        ("[{\"port\":53}]", "$.body.dnsResolvers[0].address"),
        ("[{\"address\":\"1.1.1.1\",\"port\":\"53\"}]", "$.body.dnsResolvers[0].port"),
        ("[{\"address\":\"1.1.1.1\",\"port\":true}]", "$.body.dnsResolvers[0].port"),
        ("[{\"address\":1,\"port\":53}]", "$.body.dnsResolvers[0].address"),
        ("[{\"address\":null,\"port\":53}]", "$.body.dnsResolvers[0].address"),
        ("[{\"address\":\"1.1.1.1\",\"port\":null}]", "$.body.dnsResolvers[0].port"),
        ("[\"1.1.1.1\"]", "$.body.dnsResolvers[0]"),
        ("[null]", "$.body.dnsResolvers[0]"),
        ("{\"address\":\"1.1.1.1\",\"port\":53}", "$.body.dnsResolvers"),
        ("\"1.1.1.1\"", "$.body.dnsResolvers")
    ])
    func `A resolver of the wrong shape is a wrong shape, never a default`(resolvers: String, path: String) {
        #expect(throws: SchemaError.wrongShape(path: path)) {
            try SchemaCodec.decode(SecurityPolicy.self, from: document(resolvers: resolvers))
        }
    }
    
    @Test(arguments: ["53.5", "99999999999999999999"])
    func `A port that is no 64-bit integer is refused, so it never wraps to a valid one`(port: String) {
        let resolvers = "[{\"address\":\"1.1.1.1\",\"port\":\(port)}]"
        
        #expect(throws: SchemaError.wrongShape(path: "$")) {
            try SchemaCodec.decode(SecurityPolicy.self, from: document(resolvers: resolvers))
        }
    }
    
    @Test
    func `An explicit null list is refused instead of read as absent`() {
        #expect(throws: SchemaError.unknownField(path: "$.body")) {
            try SchemaCodec.decode(SecurityPolicy.self, from: document(resolvers: "null"))
        }
    }
    
    @Test
    func `An unknown field in a resolver is refused instead of ignored`() {
        let misspelled = "[{\"address\":\"1.1.1.1\",\"port\":53,\"prot\":\"tcp\"}]"
        
        #expect(throws: SchemaError.unknownField(path: "$.body.dnsResolvers[0]")) {
            try SchemaCodec.decode(SecurityPolicy.self, from: document(resolvers: misspelled))
        }
    }
    
    @Test
    func `A repeated resolvers key is refused, so every parser reads the same resolver`() {
        let data = Data("""
        {"schema":"wardaxis.security-policy","schemaVersion":1,"body":{"identifier":"p","revision":3,"mode":"enforce",\
        "defaultAction":"allow","rules":[],"dnsResolvers":[\(entry("1.1.1.1"))],"dnsResolvers":[\(entry("8.8.8.8"))]}}
        """.utf8)
        
        #expect(throws: SchemaError.duplicateField) {
            try SchemaCodec.decode(SecurityPolicy.self, from: data)
        }
    }
    
    // MARK: - Bounds
    
    @Test
    func `A document over 64 KiB is refused before any resolver is read`() {
        let padded = document(resolvers: list(entry("1.1.1.1")), padding: SchemaLimits.maximumDocumentSize)
        
        #expect(padded.count > SchemaLimits.maximumDocumentSize)
        #expect(throws: SchemaError.outOfBounds) {
            try SchemaCodec.decode(SecurityPolicy.self, from: padded)
        }
    }
    
    // MARK: - Snapshot
    
    @Test
    func `A snapshot carries the resolvers of its own policy`() throws {
        let policy = try SchemaCodec.decode(SecurityPolicy.self, from: document(resolvers: list(entry("1.1.1.1"), entry("2001:db8::53", 5353))))
        let bare = try SchemaCodec.decode(SecurityPolicy.self, from: document(resolvers: nil))
        
        #expect(try PolicySnapshot(compiling: policy).dnsResolvers == policy.dnsResolvers)
        #expect(try PolicySnapshot(compiling: bare).dnsResolvers == nil)
    }
    
    @Test
    func `The audit baseline names no resolver`() throws {
        #expect(ProviderPolicyLoader.baseline.dnsResolvers == nil)
        #expect(try PolicySnapshot(compiling: ProviderPolicyLoader.baseline).dnsResolvers == nil)
    }
}
