//
//  SystemExtensionIdentifier.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Resolves the identifier of an embedded system extension from the app's Info.plist.
enum SystemExtensionIdentifier {
    /// Upper bound for a bundle identifier, so a corrupt value cannot grow without limit.
    static let maxLength = 255
    
    /// Returns the identifier when it names a direct child of the host app's bundle ID. Fails closed
    /// (ADR 0006 D2): the OS activates only extensions embedded in the calling app, and the app rejects
    /// any other value. Rejected: a missing, empty, oversize or unexpanded (`$(…)`) value; another
    /// prefix; a sibling such as `<host>evil.x`; nested segments; characters outside `[A-Za-z0-9-]`.
    static func resolve(rawValue: String?, hostBundleID: String?) throws(SystemExtensionError) -> String {
        guard let rawValue, let hostBundleID, !hostBundleID.isEmpty,
              rawValue.utf8.count <= maxLength
        else {
            throw .invalidIdentifier
        }
        let prefix = hostBundleID + "."
        guard rawValue.hasPrefix(prefix) else {
            throw .invalidIdentifier
        }
        let segment = rawValue.dropFirst(prefix.count)
        guard !segment.isEmpty,
              segment.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") })
        else {
            throw .invalidIdentifier
        }
        return rawValue
    }
    
    /// Resolves the identifier of `component` from a bundle's Info.plist and bundle ID.
    static func resolve(in bundle: Bundle, component: SystemExtensionComponent) throws(SystemExtensionError) -> String {
        try resolve(in: bundle, infoKey: component.infoPlistKey)
    }
    
    /// Resolves the identifier stored under `infoKey` in a bundle's Info.plist, under the same rules,
    /// for an embedded extension that is not a system extension.
    static func resolve(in bundle: Bundle, infoKey: String) throws(SystemExtensionError) -> String {
        try resolve(
            rawValue: bundle.object(forInfoDictionaryKey: infoKey) as? String,
            hostBundleID: bundle.bundleIdentifier
        )
    }
}
