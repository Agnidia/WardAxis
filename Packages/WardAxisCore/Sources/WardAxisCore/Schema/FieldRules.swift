//
//  FieldRules.swift
//
//  Created on 26.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Lexical rules shared by the schemas. Each accepts ASCII only, so two
/// strings that look the same always compare the same.
public enum FieldRules {
    /// A policy or rule identifier: 1–128 of `A–Z a–z 0–9 . _ -`, starting alphanumeric.
    public static func isIdentifier(_ value: String) -> Bool {
        isToken(value, maximumLength: SchemaLimits.maximumIdentifierLength)
    }
    
    /// A code-signing identifier: 1–255 of `A–Z a–z 0–9 . _ -`, starting alphanumeric.
    public static func isSigningIdentifier(_ value: String) -> Bool {
        isToken(value, maximumLength: SchemaLimits.maximumSigningIdentifierLength)
    }
    
    /// A bundle identifier: 1–255 of `A–Z a–z 0–9 . -`, starting alphanumeric.
    /// Narrower than a signing identifier: no `_`, which `CFBundleIdentifier`
    /// does not allow, and no byte that can leave a path component or a code
    /// requirement string.
    public static func isBundleIdentifier(_ value: String) -> Bool {
        let bytes = value.utf8
        guard let first = bytes.first, bytes.count <= SchemaLimits.maximumSigningIdentifierLength, ASCII.isAlphanumeric(first) else {
            return false
        }
        return bytes.allSatisfy { ASCII.isAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") }
    }
    
    /// An Apple Developer Team ID: exactly ten of `A–Z 0–9`.
    public static func isTeamIdentifier(_ value: String) -> Bool {
        value.utf8.count == SchemaLimits.teamIdentifierLength && value.utf8.allSatisfy { isUpperAlphanumeric($0) }
    }
    
    /// A canonical host name: lowercase LDH labels of 1–63 bytes, 253 bytes in
    /// all, no trailing dot. Internationalized names must arrive as punycode.
    /// Lowercase only, so a matcher never has to case-fold untrusted input.
    public static func isHostName(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (1...SchemaLimits.maximumHostNameLength).contains(bytes.count) else {
            return false
        }
        let labels = bytes.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        // An all-numeric last label reads as an IP address (`999.0.0.1`, `127.1`), never a name (RFC 3696 §2).
        guard let last = labels.last, !last.allSatisfy(ASCII.digits.contains), !isNumericAddress(labels) else {
            return false
        }
        return labels.allSatisfy { label in
            guard (1...SchemaLimits.maximumHostLabelLength).contains(label.count),
                  label.first != UInt8(ascii: "-"),
                  label.last != UInt8(ascii: "-")
            else {
                return false
            }
            return label.allSatisfy { isLowerAlphanumeric($0) || $0 == UInt8(ascii: "-") }
        }
    }
    
    /// A host name, or `*.` and a host name of at least two labels for any subdomain of it.
    /// The rule does not consult a public-suffix list, so `*.co.uk` passes (ADR 0011 D3).
    public static func isHostPattern(_ value: String) -> Bool {
        guard value.hasPrefix("*.") else {
            return isHostName(value)
        }
        let suffix = value.dropFirst(2)
        // `*.com` would match a whole top-level domain.
        return suffix.contains(".") && isHostName(String(suffix))
    }
    
    /// A host name or an IPv4 or IPv6 literal, as a flow reports its remote end.
    static func isRemoteHost(_ value: String) -> Bool {
        isHostName(value) || isCanonicalIPv4(value) || isCanonicalIPv6(value)
    }
    
    /// Four decimal octets with no leading zero. Refuses the short, octal and
    /// hex forms (`127.1`, `010.0.0.1`, `0x7f.0.0.1`) that system parsers accept,
    /// so one address has one spelling.
    public static func isCanonicalIPv4(_ value: String) -> Bool {
        let octets = value.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { octet in
            guard isCanonicalDecimal(octet, maximumDigits: 3),
                  let number = Int(String(decoding: octet, as: UTF8.self))
            else {
                return false
            }
            return number <= 255
        }
    }
    
    /// The RFC 5952 text form only: lowercase, no leading zeros, the longest run
    /// of two or more zero groups shortened to `::`. Refuses a zone (`%en0`),
    /// whose meaning depends on the device, and an embedded IPv4 tail.
    public static func isCanonicalIPv6(_ value: String) -> Bool {
        guard let groups = ipv6Groups(value) else {
            return false
        }
        return canonicalIPv6(groups) == value
    }
    
    /// The one canonical text (``isCanonicalIPv4(_:)``) of 4 address bytes, or of 16 bytes as
    /// IPv6 (``isCanonicalIPv6(_:)``); `nil` for any other length. For an address read as bytes,
    /// so it reaches validation in the one spelling a policy uses.
    public static func canonicalAddressText(_ bytes: [UInt8]) -> String? {
        switch bytes.count {
        case 4:
            return bytes.map { String($0) }.joined(separator: ".")
        case 16:
            let groups = stride(from: 0, to: 16, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
            return canonicalIPv6(groups)
        default:
            return nil
        }
    }
    
    public static func isPort(_ value: Int) -> Bool {
        SchemaLimits.validPorts.contains(value)
    }
    
    /// A network in CIDR form: a canonical IPv4 (``isCanonicalIPv4(_:)``) or IPv6
    /// (``isCanonicalIPv6(_:)``) address, `/`, and a decimal prefix length with no
    /// leading zero (0–32 or 0–128). Every bit after the prefix must be zero, so
    /// `192.0.2.1/24` is refused and one network has one spelling.
    public static func isCanonicalNetwork(_ value: String) -> Bool {
        canonicalNetwork(value) != nil
    }
    
    /// The address bytes (4 for IPv4, 16 for IPv6) and prefix length of a
    /// network that passes ``isCanonicalNetwork(_:)``; `nil` for any other
    /// string. Validation and matching share this one parse, so a matcher
    /// never reads a network that validation would refuse.
    public static func canonicalNetwork(_ value: String) -> (bytes: [UInt8], prefixLength: Int)? {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
              isCanonicalDecimal(parts[1].utf8, maximumDigits: 3),
              let prefix = Int(parts[1])
        else {
            return nil
        }
        let address = String(parts[0])
        let bytes: [UInt8]
        let width: Int
        if isCanonicalIPv4(address) {
            bytes = address.split(separator: ".").compactMap { UInt8($0) }
            width = SchemaLimits.ipv4Bits
        } else if isCanonicalIPv6(address), let groups = ipv6Groups(address) {
            bytes = groups.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            width = SchemaLimits.ipv6Bits
        } else {
            return nil
        }
        guard prefix <= width, hostBitsAreZero(bytes, prefix: prefix), !isIPv4MappedNetwork(bytes, prefix: prefix) else {
            return nil
        }
        return (bytes, prefix)
    }
    
    // MARK: - Private
    
    /// A network inside `::ffff:0:0/96` names IPv4 destinations, but a plain
    /// IPv4 flow never meets an IPv6 rule. It must be written as IPv4 (ADR 0018 D1).
    private static func isIPv4MappedNetwork(_ bytes: [UInt8], prefix: Int) -> Bool {
        bytes.count == 16 && prefix >= 96 && bytes[..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
    }
    
    private static func hostBitsAreZero(_ bytes: [UInt8], prefix: Int) -> Bool {
        for (index, byte) in bytes.enumerated() {
            let networkBits = min(max(prefix - index * 8, 0), 8)
            let hostMask: UInt8 = networkBits == 8 ? 0 : UInt8(0xFF) >> networkBits
            if byte & hostMask != 0 {
                return false
            }
        }
        return true
    }
    
    private static func isNumericAddress(_ labels: [ArraySlice<UInt8>]) -> Bool {
        guard (1...4).contains(labels.count) else { return false }
        return labels.allSatisfy { label in
            if label.starts(with: [UInt8(ascii: "0"), UInt8(ascii: "x")]) {
                let digits = label.dropFirst(2)
                return !digits.isEmpty && digits.allSatisfy(ASCII.isLowercaseHexDigit)
            }
            return !label.isEmpty && label.allSatisfy(ASCII.digits.contains)
        }
    }
    
    /// Throws ``SchemaViolation/Reason/malformedIdentifier`` at `key` unless `value` passes ``isIdentifier(_:)``.
    public static func requireIdentifier(_ value: String, at path: String, _ key: some CodingKey) throws(SchemaViolation) {
        guard isIdentifier(value) else {
            throw SchemaViolation(at: path, key, reason: .malformedIdentifier)
        }
    }
    
    /// Throws ``SchemaViolation/Reason/malformedIdentifier`` at `key` unless `value` is absent
    /// or passes ``isSigningIdentifier(_:)``. Bundle identifiers use the same grammar.
    public static func requireSigningIdentifier(_ value: String?, at path: String, _ key: some CodingKey) throws(SchemaViolation) {
        if let value, !isSigningIdentifier(value) {
            throw SchemaViolation(at: path, key, reason: .malformedIdentifier)
        }
    }
    
    /// Throws ``SchemaViolation/Reason/outOfRange`` at `key` below ``SchemaLimits/minimumRevision``.
    public static func requireRevision(_ value: Int64, at path: String, _ key: some CodingKey) throws(SchemaViolation) {
        guard value >= SchemaLimits.minimumRevision else {
            throw SchemaViolation(at: path, key, reason: .outOfRange)
        }
    }
    
    /// Decimal digits with no leading zero, so `010` cannot read as octal and
    /// one number has one spelling.
    public static func isCanonicalDecimal(_ digits: some Collection<UInt8>, maximumDigits: Int) -> Bool {
        (1...maximumDigits).contains(digits.count)
            && digits.allSatisfy(ASCII.digits.contains)
            && (digits.count == 1 || digits.first != UInt8(ascii: "0"))
    }
    
    private static func ipv6Groups(_ value: String) -> [UInt16]? {
        let bytes = Array(value.utf8)
        guard bytes.count <= SchemaLimits.maximumIPv6TextLength, bytes.allSatisfy({ ASCII.isLowercaseHexDigit($0) || $0 == UInt8(ascii: ":") }) else {
            return nil
        }
        let halves = value.components(separatedBy: "::")
        guard halves.count <= 2 else {
            return nil
        }
        func parse(_ part: String) -> [UInt16]? {
            guard !part.isEmpty else {
                return []
            }
            var groups: [UInt16] = []
            for group in part.split(separator: ":", omittingEmptySubsequences: false) {
                guard (1...4).contains(group.count), let number = UInt16(group, radix: 16) else {
                    return nil
                }
                groups.append(number)
            }
            return groups
        }
        guard let head = parse(halves[0]) else {
            return nil
        }
        if halves.count == 1 {
            return head.count == 8 ? head : nil
        }
        guard let tail = parse(halves[1]), head.count + tail.count < 8 else {
            return nil
        }
        return head + Array(repeating: 0, count: 8 - head.count - tail.count) + tail
    }
    
    private static func canonicalIPv6(_ groups: [UInt16]) -> String {
        var bestStart = -1
        var bestLength = 1
        var index = 0
        while index < groups.count {
            guard groups[index] == 0 else {
                index += 1
                continue
            }
            let start = index
            while index < groups.count, groups[index] == 0 {
                index += 1
            }
            if index - start > bestLength {
                bestStart = start
                bestLength = index - start
            }
        }
        let text = groups.map { String($0, radix: 16) }
        guard bestStart >= 0 else {
            return text.joined(separator: ":")
        }
        let head = text[..<bestStart].joined(separator: ":")
        let tail = text[(bestStart + bestLength)...].joined(separator: ":")
        return head + "::" + tail
    }
    
    private static func isToken(_ value: String, maximumLength: Int) -> Bool {
        let bytes = value.utf8
        guard let first = bytes.first, bytes.count <= maximumLength, ASCII.isAlphanumeric(first) else {
            return false
        }
        return bytes.allSatisfy(ASCII.isTokenByte)
    }
    
    private static func isLowerAlphanumeric(_ byte: UInt8) -> Bool {
        ASCII.lowercaseLetters.contains(byte) || ASCII.digits.contains(byte)
    }
    
    private static func isUpperAlphanumeric(_ byte: UInt8) -> Bool {
        ASCII.uppercaseLetters.contains(byte) || ASCII.digits.contains(byte)
    }
}
