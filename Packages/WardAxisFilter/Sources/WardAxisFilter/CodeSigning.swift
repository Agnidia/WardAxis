//
//  CodeSigning.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if os(macOS)
import Foundation
import Security

/// The Security calls the identity checks and the channel share, so each reads a signature and
/// compiles a requirement the same way. Every failure reads as `nil`: a caller fails closed and
/// never sees a Security status.
enum CodeSigning {
    /// `text` compiled, or `nil` when Security refuses it.
    static func requirement(compiling text: String) -> SecRequirement? {
        var compiled: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess else {
            return nil
        }
        return compiled
    }
    
    /// The signing information `flags` select.
    static func signingInformation(_ code: SecStaticCode, flags: UInt32) -> [String: Any]? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: flags), &information) == errSecSuccess else {
            return nil
        }
        return information as? [String: Any]
    }
    
    /// The kernel's view of a running process, not the file's. A dynamic `SecCode` is accepted
    /// where `SecStaticCode` is declared; with `kSecCSDynamicInformation` the answer reads no
    /// code from disk.
    static func dynamicInformation(_ code: SecCode) -> [String: Any]? {
        signingInformation(unsafeBitCast(code, to: SecStaticCode.self), flags: kSecCSDynamicInformation)
    }
}
#endif
