//
//  FieldRulesTests.swift
//
//  Created on 26.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxisCore

@Suite("Field rules")
struct FieldRulesTests {
    @Test(arguments: ["example.com", "a.b.c", "xn--bcher-kva.example", "a-b.example", String(repeating: "a", count: SchemaLimits.maximumHostLabelLength) + ".com"])
    func `Canonical host names are accepted`(host: String) {
        #expect(FieldRules.isHostName(host))
    }
    
    @Test(arguments: [
        "", "Example.com", "example.com.", ".example.com", "exa mple.com", "-a.example", "a-.example",
        "bücher.example", "ex\u{0430}mple.com", "example.com/path", "a..b", "999.0.0.1", "127.1", "192.0.2.10",
        String(repeating: "a", count: SchemaLimits.maximumHostLabelLength + 1) + ".com",
        Array(repeating: String(repeating: "a", count: SchemaLimits.maximumHostLabelLength), count: 4).joined(separator: ".") + ".com"
    ])
    func `Non-canonical host names are refused`(host: String) {
        #expect(!FieldRules.isHostName(host))
    }
    
    /// `*.co.uk` passes: the rule counts labels and has no public-suffix list (ADR 0011 D3).
    @Test(arguments: [("*.example.com", true), ("*.co.uk", true), ("*.com", false), ("*example.com", false), ("a.*.example.com", false), ("**.example.com", false)])
    func `A wildcard needs at least two labels after the star`(pattern: String, isValid: Bool) {
        #expect(FieldRules.isHostPattern(pattern) == isValid)
    }
    
    @Test(arguments: [
        ("192.0.2.10", true), ("0.0.0.0", true), ("255.255.255.255", true), ("example.com", true),
        ("2001:db8::1", true), ("::1", true), ("::", true), ("1::", true), ("2001:db8:0:1:1:1:1:1", true),
        ("999.0.0.1", false), ("127.1", false), ("1", false), ("0x7f.0.0.1", false), ("010.0.0.1", false), ("192.0.2.256", false),
        ("[2001:db8::1]", false), ("2001:DB8::1", false), ("fe80::1%en0", false), ("2001:db8:0:0:0:0:0:1", false),
        ("2001:0db8::1", false), ("2001:db8::0:1", false), ("::ffff:192.0.2.1", false), ("1:2:3:4:5:6:7:8:9", false), ("1::2::3", false)
    ])
    func `A remote host is a host name or a canonical IP literal`(host: String, isValid: Bool) {
        #expect(FieldRules.isRemoteHost(host) == isValid)
    }
    
    @Test(arguments: [("EXAMPLE001", true), ("example001", false), ("EXAMPLE01", false), ("EXAMPLE0011", false), ("EXAMPLE-01", false)])
    func `A Team ID is ten uppercase alphanumerics`(team: String, isValid: Bool) {
        #expect(FieldRules.isTeamIdentifier(team) == isValid)
    }
    
    @Test(arguments: [("com.example.app", true), ("a", true), (".hidden", false), ("com/example", false), ("com.ex\u{0430}mple", false), (String(repeating: "a", count: SchemaLimits.maximumSigningIdentifierLength + 1), false)])
    func `A signing identifier is an ASCII token of at most 255 bytes`(identifier: String, isValid: Bool) {
        #expect(FieldRules.isSigningIdentifier(identifier) == isValid)
    }
    
    @Test(arguments: [
        ("com.example.app", true), ("a", true), ("com.example-app.1", true),
        (String(repeating: "a", count: SchemaLimits.maximumSigningIdentifierLength), true),
        ("", false), ("com.example_app", false), (".hidden", false), ("-app", false), ("..", false),
        ("com/example", false), ("com example", false), ("com\"example", false), ("com.ex\u{0430}mple", false),
        (String(repeating: "a", count: SchemaLimits.maximumSigningIdentifierLength + 1), false)
    ])
    func `A bundle identifier is [A-Za-z0-9.-] of at most 255 bytes, starting alphanumeric, with no underscore`(identifier: String, isValid: Bool) {
        #expect(FieldRules.isBundleIdentifier(identifier) == isValid)
    }
    
    @Test(arguments: [("0", true), ("7", true), ("65535", true), ("", false), ("00", false), ("053", false), ("+1", false), ("1 ", false), ("\u{0661}", false), ("123456", false)])
    func `A canonical decimal has no sign, space, non-ASCII digit or leading zero, and bounded length`(text: String, isValid: Bool) {
        #expect(FieldRules.isCanonicalDecimal(text.utf8, maximumDigits: 5) == isValid)
    }
    
    @Test
    func `A token byte is ASCII alphanumeric, dot, underscore or hyphen only`() {
        let accepted = Set((0...UInt8.max).filter(ASCII.isTokenByte))
        let expected = Set(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-".utf8))
        #expect(accepted == expected)
    }
    
    @Test
    func `Whole seconds cut a fraction down and leave a whole second as it is`() {
        let whole = Date(timeIntervalSince1970: 1_795_687_200)
        #expect(SchemaCodec.wholeSeconds(whole.addingTimeInterval(0.999)) == whole)
        #expect(SchemaCodec.isWholeSeconds(whole))
        #expect(!SchemaCodec.isWholeSeconds(whole.addingTimeInterval(0.5)))
    }
    
    @Test(arguments: ["0x7f000001", "0x7f.0x0.0x0.0x1", "127.0x0.0x0.0x1", "0x7f.1", "0177.0.0.1", "2130706433", "127.1"])
    func `Numeric address alternatives are neither host names nor policy patterns`(host: String) {
        #expect(!FieldRules.isHostName(host))
        #expect(!FieldRules.isHostPattern(host))
        #expect(!FieldRules.isRemoteHost(host))
    }
    
    @Test(arguments: ["0x7f.example.com", "example0x1.com", "localhost", "example.com"])
    func `Non-numeric host names remain valid`(host: String) {
        #expect(FieldRules.isHostName(host))
    }
    
    @Test(arguments: ["192.0.2.0/24", "0.0.0.0/0", "198.51.100.7/32", "10.0.0.0/8", "2001:db8::/32", "::/0", "fe80::/10", "2001:db8::1/128"])
    func `A canonical network with zero host bits is accepted`(network: String) {
        #expect(FieldRules.isCanonicalNetwork(network))
    }
    
    @Test(arguments: [
        "", "192.0.2.0", "/24", "192.0.2.0/", "192.0.2.0/24/8", "192.0.2.1/24", "192.0.2.0/33", "192.0.2.0/024", "192.0.2.0/-1",
        "192.0.2.0/+8", "192.0.2.0/ 24", "192.000.2.0/24", "0x7f.0.0.0/8", "127.1/8", "2001:DB8::/32", "2001:0db8::/32",
        "2001:db8::1/32", "2001:db8::/129", "fe80::%en0/64", "::ffff:192.0.2.0/120", "::ffff:c000:200/120", "::ffff:0:0/96",
        "::ffff:c000:201/128", "example.com/24", "2001:db8::/0032"
    ])
    func `Any other network spelling is refused`(network: String) {
        #expect(!FieldRules.isCanonicalNetwork(network))
        #expect(FieldRules.canonicalNetwork(network) == nil)
    }
    
    @Test
    func `A canonical network parses to its address bytes and prefix length`() throws {
        let ipv4 = try #require(FieldRules.canonicalNetwork("192.0.2.0/24"))
        #expect(ipv4.bytes == [192, 0, 2, 0])
        #expect(ipv4.prefixLength == 24)
        let ipv6 = try #require(FieldRules.canonicalNetwork("2001:db8::/32"))
        #expect(ipv6.bytes == [0x20, 0x01, 0x0D, 0xB8] + Array(repeating: 0, count: 12))
        #expect(ipv6.prefixLength == 32)
        let any = try #require(FieldRules.canonicalNetwork("::/0"))
        #expect(any.bytes == Array(repeating: 0, count: 16))
        #expect(any.prefixLength == 0)
    }
}
