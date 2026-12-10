//
//  KeywordDatabaseText.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The protobuf text format of the PIR `KeywordDatabase` that `PIRProcessDatabase` reads: one row
/// per keyword, value `1`, as Apple's Bloom filter tool writes it.
///
/// A keyword is an ASCII host name, but the writer escapes every byte that text format does not
/// carry as is, so no keyword can end its string early or start another field.
package enum KeywordDatabaseText {
    package static func render(_ keywords: [String]) -> String {
        var text = ""
        for keyword in keywords {
            text += "rows {\n  keyword: \"\(escaped(keyword))\"\n  value: \"1\"\n}\n"
        }
        return text
    }
    
    /// Quote, apostrophe and backslash get a backslash, line breaks and tabs their short escape,
    /// and every other byte outside printable ASCII a three-digit octal escape, as SwiftProtobuf writes bytes.
    package static func escaped(_ keyword: String) -> String {
        var result = ""
        for byte in keyword.utf8 {
            switch byte {
            case UInt8(ascii: "\""): result += "\\\""
            case UInt8(ascii: "'"): result += "\\'"
            case UInt8(ascii: "\\"): result += "\\\\"
            case UInt8(ascii: "\n"): result += "\\n"
            case UInt8(ascii: "\r"): result += "\\r"
            case UInt8(ascii: "\t"): result += "\\t"
            case 0x20...0x7E: result.unicodeScalars.append(Unicode.Scalar(byte))
            default: result += "\\" + octal(byte)
            }
        }
        return result
    }
    
    private static func octal(_ byte: UInt8) -> String {
        let digits = String(byte, radix: 8)
        return String(repeating: "0", count: 3 - digits.count) + digits
    }
}
