//
//  ASCII.swift
//
//  Created on 26.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Byte-level checks on untrusted text. Only ASCII is touched, so no locale or Unicode case
/// mapping can make a non-ASCII byte look like an accepted one. ``FieldRules``,
/// ``BoundedJSON`` and the policy matchers share these ranges, so grammars cannot drift.
public enum ASCII {
    public static let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
    public static let lowercaseLetters = UInt8(ascii: "a")...UInt8(ascii: "z")
    public static let uppercaseLetters = UInt8(ascii: "A")...UInt8(ascii: "Z")
    public static let lowercaseHexLetters = UInt8(ascii: "a")...UInt8(ascii: "f")
    public static let uppercaseHexLetters = UInt8(ascii: "A")...UInt8(ascii: "F")
    
    /// `0-9` and `a-f`: the only hex digits a canonical form may hold.
    public static func isLowercaseHexDigit(_ byte: UInt8) -> Bool {
        digits.contains(byte) || lowercaseHexLetters.contains(byte)
    }
    
    /// `A-Z`, `a-z` and `0-9`.
    public static func isAlphanumeric(_ byte: UInt8) -> Bool {
        digits.contains(byte) || lowercaseLetters.contains(byte) || uppercaseLetters.contains(byte)
    }
    
    /// `A-Z`, `a-z`, `0-9`, `.`, `_` and `-`: no quote, space, separator or
    /// operator, so a token is safe in a path, a log or a code requirement.
    public static func isTokenByte(_ byte: UInt8) -> Bool {
        isAlphanumeric(byte) || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
    }
    
    /// `0-9`, `a-f` and `A-F`.
    public static func isHexDigit(_ byte: UInt8) -> Bool {
        isLowercaseHexDigit(byte) || uppercaseHexLetters.contains(byte)
    }
    
    /// Folds `A-Z` to `a-z` and leaves every other byte as it is, so the result
    /// has exactly the input's bytes outside ASCII letters.
    public static func lowercased(_ value: some StringProtocol) -> String {
        String(decoding: value.utf8.map(lowercased), as: UTF8.self)
    }
    
    /// The same fold for one byte, so byte-level matchers fold exactly as the string form does.
    public static func lowercased(_ byte: UInt8) -> UInt8 {
        uppercaseLetters.contains(byte) ? byte | 0x20 : byte
    }
}
