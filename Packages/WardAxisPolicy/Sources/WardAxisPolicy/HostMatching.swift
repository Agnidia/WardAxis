//
//  HostMatching.swift
//
//  Created on 27.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// The host name of one flow in the canonical form of a policy host name
/// (``WardAxisCore/FieldRules/isHostName(_:)``): ASCII, lowercase, punycode
/// labels, no trailing dot. ASCII only, so `==` is byte equality (ADR 0017 D1).
public struct FlowHost: Sendable, Hashable {
    public let name: String
    
    /// Normalizes a host name as a provider or the network reported it.
    /// `nil` when the name has no canonical form or is an IP literal; see ``observed(reportedName:)``.
    public init?(normalizing reported: String) {
        guard case .name(let name) = Self.canonicalize(reported) else {
            return nil
        }
        self.name = name
    }
    
    /// The observed host of a flow whose provider reported a name (ADR 0017 D3).
    /// An IP literal is `.known(nil)`, so network rules decide it. A name with
    /// no canonical form is `unknown` and never escapes a deny.
    public static func observed(reportedName: String) -> Observed<FlowHost?> {
        switch canonicalize(reportedName) {
        case .name(let name): .known(FlowHost(canonical: name))
        case .address: .known(nil)
        case .malformed: .unknown
        }
    }
    
    /// The observed host of a DNS query: the labels of the name as they sit on the wire
    /// (ADR 0031, ADR 0033).
    ///
    /// Trust boundary: TB10. A DNS label is any byte string, so the labels are read before
    /// they are joined: a dot inside a label would otherwise read as two labels, and a raw
    /// non-ASCII byte would take the IDNA path to a name that the resolver never queries
    /// (ADR 0017 H6). The root name, an empty or over-long label, a `0x2E` byte or a byte
    /// outside letters, digits, hyphen and underscore is `unknown`, so a deny still applies.
    /// The underscore of SRV, DKIM and DMARC names is admitted here only: policy patterns
    /// stay letters, digits and hyphen, so an exact rule never matches such a name and a
    /// wildcard rule matches it on the label boundary. A name that reads as an IP literal
    /// is `.known(nil)`: a query for it is not a host. Case is folded as in ADR 0017 D1.
    public static func observed(dnsLabels labels: [[UInt8]]) -> Observed<FlowHost?> {
        guard !labels.isEmpty else {
            return .unknown
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(SchemaLimits.maximumHostNameLength)
        for (index, label) in labels.enumerated() {
            guard (1...SchemaLimits.maximumHostLabelLength).contains(label.count),
                  label.allSatisfy(isDNSLabelByte)
            else {
                return .unknown
            }
            if index > 0 {
                bytes.append(UInt8(ascii: "."))
            }
            bytes.append(contentsOf: label.lazy.map { ASCII.uppercaseLetters.contains($0) ? $0 | 0x20 : $0 })
            // Each label adds at least two bytes, so this also bounds the loop.
            guard bytes.count <= SchemaLimits.maximumHostNameLength else {
                return .unknown
            }
        }
        let name = String(decoding: bytes, as: UTF8.self)
        if FlowAddress(reported: name) != nil {
            return .known(nil)
        }
        // The grammar of ``FieldRules/isHostName(_:)`` with `_` standing for a letter: every
        // other rule (hyphens, the numeric last label) is the one a policy name obeys.
        let grammarForm = String(decoding: bytes.lazy.map { $0 == UInt8(ascii: "_") ? UInt8(ascii: "a") : $0 }, as: UTF8.self)
        guard FieldRules.isHostName(grammarForm), hasValidALabels(name) else {
            return .unknown
        }
        return .known(FlowHost(canonical: name))
    }
    
    private static func isDNSLabelByte(_ byte: UInt8) -> Bool {
        ASCII.isAlphanumeric(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
    }
    
    /// Whether a policy host pattern (``WardAxisCore/FieldRules/isHostPattern(_:)``)
    /// covers this host, label-aware and byte-exact (ADR 0017 D2). The pattern
    /// must be validated: `*.com` would cover every `.com` host.
    /// ``PolicyMatch/evaluateHost(_:)`` never passes it one that is not.
    public func matches(_ pattern: String) -> Bool {
        let host = name.utf8
        guard pattern.hasPrefix("*.") else {
            return host.elementsEqual(pattern.utf8)
        }
        // Keep the dot in the suffix, so the match ends on a label boundary.
        let suffix = pattern.utf8.dropFirst()
        return host.count > suffix.count && host.suffix(suffix.count).elementsEqual(suffix)
    }
    
    // MARK: - Private
    
    private enum Canonical {
        case name(String)
        case address
        case malformed
    }
    
    /// Code points that UTS 46 transitional and nontransitional processing map
    /// differently, so the connecting stack may resolve another name (ADR 0017 D1).
    private static let deviations: Set<Unicode.Scalar> = ["\u{00DF}", "\u{03C2}", "\u{200C}", "\u{200D}"]
    
    private init(canonical name: String) {
        self.name = name
    }
    
    private static func canonicalize(_ reported: String) -> Canonical {
        // Bound before any mapping (ADR 0017 H5).
        guard reported.utf8.count <= PolicyLimits.maximumReportedHostLength else {
            return .malformed
        }
        var name: String
        if reported.utf8.allSatisfy({ $0 < 0x80 }) {
            // Folding A–Z only adds no character, so ASCII never depends on Foundation's mapping.
            name = ASCII.lowercased(reported)
        } else {
            guard let encoded = idnaEncoded(reported) else {
                return .malformed
            }
            name = encoded
        }
        // One trailing dot is the same fully qualified name; a second stays and is refused.
        if name.utf8.last == UInt8(ascii: ".") {
            name.removeLast()
        }
        // The network side's grammar, so every literal it reads reaches the network rules (ADR 0018 D3).
        if FlowAddress(reported: name) != nil {
            return .address
        }
        guard FieldRules.isHostName(name) else {
            // Short, octal and hex IPv4 forms land here: a deny still applies to them.
            return .malformed
        }
        return hasValidALabels(name) ? .name(name) : .malformed
    }
    
    /// UTS 46 nontransitional mapping to punycode, lowercase. `nil` when Foundation
    /// cannot map the input: it returns that part percent-encoded.
    private static func idnaEncoded(_ value: String) -> String? {
        var components = URLComponents()
        components.host = value
        guard let encoded = components.encodedHost, encoded.utf8.allSatisfy({ $0 < 0x80 && $0 != UInt8(ascii: "%") }) else {
            return nil
        }
        return ASCII.lowercased(encoded)
    }
    
    /// Every `xn--` label must decode and map back to the same bytes, the UTS 46
    /// round trip, whichever path produced it. Foundation passes ASCII through
    /// unchecked, so without this `xn--zz` would be a name and `ü.xn--zz` would not.
    private static func hasValidALabels(_ name: String) -> Bool {
        name.split(separator: ".").allSatisfy { label in
            guard label.hasPrefix("xn--") else {
                return true
            }
            guard let decoded = Punycode.decode(label.dropFirst(4)),
                  !decoded.unicodeScalars.contains(where: deviations.contains)
            else {
                return false
            }
            return idnaEncoded(decoded) == String(label)
        }
    }
}

/// RFC 3492 decoding, used only to check A-labels. Input is one label of at
/// most 63 bytes, so every arithmetic step is also checked for overflow.
private enum Punycode {
    private static let base = 36
    private static let tMin = 1
    private static let tMax = 26
    private static let skew = 38
    private static let damp = 700
    
    static func decode(_ input: Substring) -> String? {
        let bytes = Array(input.utf8)
        let delimiter = bytes.lastIndex(of: UInt8(ascii: "-"))
        var output: [Unicode.Scalar] = []
        if let delimiter {
            for byte in bytes[..<delimiter] {
                guard byte < 0x80 else {
                    return nil
                }
                output.append(Unicode.Scalar(byte))
            }
        }
        var position = delimiter.map { $0 + 1 } ?? 0
        guard position < bytes.count else {
            // An A-label with no encoded part only restates ASCII; IDNA never emits one.
            return nil
        }
        var codePoint = 0x80
        var index = 0
        var bias = 72
        while position < bytes.count {
            let oldIndex = index
            var weight = 1
            var k = base
            while true {
                guard position < bytes.count, let digit = digitValue(bytes[position]) else {
                    return nil
                }
                position += 1
                let (product, productOverflow) = digit.multipliedReportingOverflow(by: weight)
                let (sum, sumOverflow) = index.addingReportingOverflow(product)
                guard !productOverflow, !sumOverflow else {
                    return nil
                }
                index = sum
                let threshold = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if digit < threshold {
                    break
                }
                let (nextWeight, weightOverflow) = weight.multipliedReportingOverflow(by: base - threshold)
                guard !weightOverflow else {
                    return nil
                }
                weight = nextWeight
                k += base
            }
            let count = output.count + 1
            bias = adapt(index - oldIndex, count: count, isFirst: oldIndex == 0)
            let (next, overflow) = codePoint.addingReportingOverflow(index / count)
            guard !overflow, let scalar = Unicode.Scalar(UInt32(clamping: next)), next <= 0x10FFFF else {
                return nil
            }
            codePoint = next
            index %= count
            output.insert(scalar, at: index)
            index += 1
        }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: output)
        return String(result)
    }
    
    private static func digitValue(_ byte: UInt8) -> Int? {
        switch byte {
        case ASCII.lowercaseLetters: Int(byte - UInt8(ascii: "a"))
        case ASCII.digits: Int(byte - UInt8(ascii: "0")) + 26
        default: nil
        }
    }
    
    private static func adapt(_ delta: Int, count: Int, isFirst: Bool) -> Int {
        var delta = isFirst ? delta / damp : delta / 2
        delta += delta / count
        var k = 0
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }
}

public extension PolicyMatch {
    /// The host criterion against one flow. A rule without the criterion matches.
    ///
    /// | Flow host | Result |
    /// |---|---|
    /// | Known, a validated pattern matches | `match` |
    /// | Known, no validated pattern matches, one bypassed validation | `unknown` |
    /// | Known, no pattern matches | `noMatch` |
    /// | `.known(nil)`: the flow has no host name | `noMatch`; network rules apply instead |
    /// | `unknown` | `unknown` |
    func evaluateHost(_ host: Observed<FlowHost?>) -> MatchResult {
        guard let compiledHosts else {
            return .match
        }
        return host.evaluate { host in
            // A pattern that bypassed validation could widen an allow or narrow a deny, so it only fails closed by action.
            compiledHosts.patterns.contains(where: host.matches) ? .match : compiledHosts.hasInvalid ? .unknown : .noMatch
        }
    }
}

extension PolicyRule {
    /// Whether the host criterion lets this rule apply to a flow.
    /// One criterion only, for tests; enforcement calls ``PolicyRule/application(to:)`` (ADR 0021 D1).
    ///
    /// An unknown or malformed host fails closed by action, as an unknown
    /// identity does (ADR 0016 D3): a `deny` rule applies and an `allow` rule
    /// does not. A disabled rule never applies.
    func hostApplies(to host: Observed<FlowHost?>) -> Bool {
        applies(match.evaluateHost(host))
    }
}
