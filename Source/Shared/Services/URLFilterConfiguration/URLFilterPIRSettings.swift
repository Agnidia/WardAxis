//
//  URLFilterPIRSettings.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// The PIR server address and token the system URL filter queries (ADR 0038 D4).
///
/// Trust boundary: the build configuration to the system. Both values come from xcconfig through
/// Info.plist and are validated here, before any system call, so a malformed value can neither reach
/// the system nor put a token on the network in clear text in a shipped build (U6). The token is not
/// a Keychain secret: it ships in every bundle and only gates the server's Privacy Pass issuance. It is
/// still never logged, and `description` hides it.
struct URLFilterPIRSettings: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Apple's Info.plist dictionary for the PIR addresses. From iOS and macOS 27.3 the system does not
    /// start a filter whose runtime address differs from it, so the app reads the address from here too.
    static let configurationInfoKey = "NSPIRConfiguration"
    static let serverURLKey = "PIRServerURL"
    static let privacyPassIssuerURLKey = "PrivacyPassIssuerURL"
    
    static let tokenInfoKey = "WAURLFilterPIRToken"
    
    /// Upper bound, so a corrupt value cannot grow without limit.
    static let maximumURLLength = 2048
    
    /// The rule of the server entry point (`Server/PIR/entrypoint.sh`), applied here unchanged: a token
    /// the server refuses to start with is a token this app refuses to send.
    static let minimumTokenLength = 16
    static let maximumTokenLength = 512
    static let tokenCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~+/=-".unicodeScalars)
    
    /// Release accepts `https` only. Debug also accepts `http`, for the LAN server of a device check.
    static var defaultAllowsInsecureHTTP: Bool {
#if DEBUG
        true
#else
        false
#endif
    }
    
    let serverURL: URL
    let token: String
    
    /// The PIR service issues its own Privacy Pass tokens, so the issuer is the server (ADR 0038 D4).
    var privacyPassIssuerURL: URL {
        serverURL
    }
    
    var description: String {
        "URLFilterPIRSettings(<redacted>)"
    }
    
    var debugDescription: String {
        description
    }
    
    /// Reads and validates the server address and the token from Info.plist. Both absent or empty is
    /// ``URLFilterConfigurationError/pirNotConfigured``; any other defect is ``URLFilterConfigurationError/pirInvalid``.
    static func resolve(in bundle: Bundle, allowsInsecureHTTP: Bool) throws(URLFilterConfigurationError) -> URLFilterPIRSettings {
        try resolve(
            rawURL: (bundle.object(forInfoDictionaryKey: configurationInfoKey) as? [String: String])?[serverURLKey],
            rawToken: bundle.object(forInfoDictionaryKey: tokenInfoKey) as? String,
            allowsInsecureHTTP: allowsInsecureHTTP
        )
    }
    
    /// Fails closed. Rejected: a missing or empty address or token; an address over ``maximumURLLength``;
    /// a scheme other than `https` (and `http` when `allowsInsecureHTTP`); no host; a user, password,
    /// path, query or fragment, because the system allows only a host in `NSPIRConfiguration`; a token shorter than ``minimumTokenLength``, longer than ``maximumTokenLength``
    /// or with a character outside ``tokenCharacters`` (`A-Za-z0-9._~+/=-`), spaces, control characters
    /// and `$(` included; an unexpanded `$(…)` value.
    static func resolve(
        rawURL: String?,
        rawToken: String?,
        allowsInsecureHTTP: Bool
    ) throws(URLFilterConfigurationError) -> URLFilterPIRSettings {
        guard let rawURL, !rawURL.isEmpty, let rawToken, !rawToken.isEmpty else {
            throw .pirNotConfigured
        }
        return try URLFilterPIRSettings(
            serverURL: validatedURL(rawURL, allowsInsecureHTTP: allowsInsecureHTTP),
            token: validatedToken(rawToken)
        )
    }
    
    private static func validatedURL(_ raw: String, allowsInsecureHTTP: Bool) throws(URLFilterConfigurationError) -> URL {
        guard raw.utf8.count <= maximumURLLength,
              !raw.isUnexpandedBuildSetting,
              let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || (allowsInsecureHTTP && scheme == "http"),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.path.isEmpty, components.query == nil, components.fragment == nil,
              let url = components.url
        else {
            throw .pirInvalid
        }
        return url
    }
    
    private static func validatedToken(_ raw: String) throws(URLFilterConfigurationError) -> String {
        guard (minimumTokenLength...maximumTokenLength).contains(raw.utf8.count),
              !raw.isUnexpandedBuildSetting,
              raw.unicodeScalars.allSatisfy({ tokenCharacters.contains($0) })
        else {
            throw .pirInvalid
        }
        return raw
    }
}
