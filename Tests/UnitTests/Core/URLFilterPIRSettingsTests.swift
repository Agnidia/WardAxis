//
//  URLFilterPIRSettingsTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

/// Trust boundary: the build configuration to the system. A PIR address or token that fails here never
/// reaches the system, so a shipped build cannot send its token in clear text (ADR 0038 U6).
@Suite("URL filter PIR settings")
struct URLFilterPIRSettingsTests {
    private static let token = "sample-token-0123456789"
    
    private static func resolve(
        _ url: String?,
        token: String? = token,
        allowsInsecureHTTP: Bool = false
    ) throws(URLFilterConfigurationError) -> URLFilterPIRSettings {
        try URLFilterPIRSettings.resolve(rawURL: url, rawToken: token, allowsInsecureHTTP: allowsInsecureHTTP)
    }
    
    // MARK: - Not configured
    
    @Test(arguments: [nil, ""] as [String?])
    func `A missing or empty address is not configured`(url: String?) {
        #expect(throws: URLFilterConfigurationError.pirNotConfigured) {
            _ = try Self.resolve(url)
        }
    }
    
    @Test(arguments: [nil, ""] as [String?])
    func `A missing or empty token is not configured`(token: String?) {
        #expect(throws: URLFilterConfigurationError.pirNotConfigured) {
            _ = try Self.resolve("https://pir.example.com", token: token)
        }
    }
    
    // MARK: - Address
    
    @Test(arguments: [
        "https://pir.example.com",
        "https://pir.example.com:8443",
        "HTTPS://pir.example.com",
        "https://192.0.2.10:8081",
        "https://[2001:db8::1]:8443"
    ])
    func `An https address with a host is accepted`(url: String) throws {
        let settings = try Self.resolve(url)
        
        #expect(settings.serverURL.scheme?.lowercased() == "https")
        #expect(settings.token == Self.token)
    }
    
    @Test(arguments: [
        "http://pir.example.com",
        "http://192.168.1.10:8081",
        "ftp://pir.example.com",
        "wss://pir.example.com",
        "file:///etc/passwd",
        "pir.example.com",
        "//pir.example.com",
        "https://",
        "https:///path",
        "https://pir.example.com/",
        "https://pir.example.com/pir",
        "https://user@pir.example.com",
        "https://user:secret@pir.example.com",
        "https://pir.example.com?token=1",
        "https://pir.example.com?",
        "https://pir.example.com#frag",
        "https://pir.example.com#",
        "https://pir example.com",
        " https://pir.example.com",
        "https://pir.example.com ",
        "https://pir.example.com\n",
        "https://$(URL_FILTER_HOST)",
        "$(URL_FILTER_PIR_SERVER_URL)"
    ])
    func `Release refuses an address that is not a plain https server`(url: String) {
        #expect(throws: URLFilterConfigurationError.pirInvalid) {
            _ = try Self.resolve(url)
        }
    }
    
    @Test(arguments: ["http://192.168.1.10:8081", "http://pir.example.com", "HTTP://pir.example.com"])
    func `Debug also accepts http`(url: String) throws {
        let settings = try Self.resolve(url, allowsInsecureHTTP: true)
        
        #expect(settings.serverURL.scheme?.lowercased() == "http")
    }
    
    @Test(arguments: [
        "ftp://pir.example.com",
        "http://",
        "http://user:secret@192.168.1.10",
        "http://192.168.1.10/pir",
        "http://192.168.1.10?x=1",
        "http://192.168.1.10#x"
    ])
    func `Debug keeps every other rule`(url: String) {
        #expect(throws: URLFilterConfigurationError.pirInvalid) {
            _ = try Self.resolve(url, allowsInsecureHTTP: true)
        }
    }
    
    @Test
    func `An address over the length bound is refused`() {
        let atBound = "https://" + String(repeating: "a", count: URLFilterPIRSettings.maximumURLLength - "https://".utf8.count - 4) + ".com"
        let over = atBound + "m"
        
        #expect(atBound.utf8.count == URLFilterPIRSettings.maximumURLLength)
        #expect((try? Self.resolve(atBound)) != nil)
        #expect(throws: URLFilterConfigurationError.pirInvalid) {
            _ = try Self.resolve(over)
        }
    }
    
    // MARK: - Token
    
    /// The server entry point accepts these and nothing else: 16 to 512 characters from `A-Za-z0-9._~+/=-`.
    @Test(arguments: [
        "A1b2-C3_d4.e5~f6",
        "0123456789abcdef",
        "abcdefghijklmnopqrstuvwxyz",
        "ABCDEFGHIJKLMNOPQRSTUVWXYZ",
        "a+b/c=d._~-eeeeee",
        "f2e94c0b7a1d3586e9c04b7a1d3586e9c04b7a1d3586e9c0",
        String(repeating: "t", count: 16),
        String(repeating: "t", count: 512)
    ])
    func `A token the server accepts is accepted`(token: String) throws {
        #expect(try Self.resolve("https://pir.example.com", token: token).token == token)
    }
    
    @Test(arguments: [
        "a",
        String(repeating: "t", count: 15),
        String(repeating: "t", count: 513),
        "has space in the token",
        " leading-token-0123456",
        "trailing-token-012345 ",
        "tab\there-0123456789",
        "line\nbreak-0123456789",
        "nul\u{0}byte-0123456789",
        "del\u{7F}ete-0123456789",
        "café-0123456789abcdef",
        "токен-0123456789abcdef",
        "emoji😀-0123456789abcd",
        // Printable ASCII the server refuses, one at a time.
        "bang!-0123456789abcdef",
        "quote\"-0123456789abcdef",
        "hash#-0123456789abcdef",
        "dollar$-0123456789abcdef",
        "percent%-0123456789abcdef",
        "amp&-0123456789abcdef",
        "apos'-0123456789abcdef",
        "paren(-0123456789abcdef",
        "paren)-0123456789abcdef",
        "star*-0123456789abcdef",
        "comma,-0123456789abcdef",
        "colon:-0123456789abcdef",
        "semi;-0123456789abcdef",
        "lt<-0123456789abcdef",
        "gt>-0123456789abcdef",
        "ques?-0123456789abcdef",
        "at@-0123456789abcdef",
        "bracket[-0123456789abcdef",
        "back\\slash-0123456789abcdef",
        "caret^-0123456789abcdef",
        "tick`-0123456789abcdef",
        "brace{-0123456789abcdef",
        "pipe|-0123456789abcdef",
        "$(URL_FILTER_PIR_TOKEN)",
        "$(TOKEN)-0123456789abcdef"
    ])
    func `A token the server refuses is refused`(token: String) {
        #expect(throws: URLFilterConfigurationError.pirInvalid) {
            _ = try Self.resolve("https://pir.example.com", token: token)
        }
    }
    
    @Test
    func `The bounds are the server's`() {
        #expect(URLFilterPIRSettings.minimumTokenLength == 16)
        #expect(URLFilterPIRSettings.maximumTokenLength == 512)
        #expect(URLFilterPIRSettings.tokenCharacters.count == 26 + 26 + 10 + 7)
    }
    
    @Test
    func `The Privacy Pass issuer is the PIR server itself`() throws {
        let settings = try Self.resolve("https://pir.example.com:8443")
        
        #expect(settings.privacyPassIssuerURL == settings.serverURL)
    }
    
    // MARK: - Redaction
    
    @Test
    func `The settings never print their token`() throws {
        let settings = try Self.resolve("https://pir.example.com")
        
        #expect(!String(describing: settings).contains(Self.token))
        #expect(!String(reflecting: settings).contains(Self.token))
        #expect(!"\(settings)".contains(Self.token))
    }
    
    // MARK: - Info.plist
    
    @Test
    func `The settings are read from the Info.plist keys the build fills`() throws {
        let host = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.example.host",
            URLFilterPIRSettings.configurationInfoKey: [URLFilterPIRSettings.serverURLKey: "https://pir.example.com"],
            URLFilterPIRSettings.tokenInfoKey: Self.token
        ])
        
        let settings = try URLFilterPIRSettings.resolve(in: host.bundle, allowsInsecureHTTP: false)
        
        #expect(settings.serverURL.absoluteString == "https://pir.example.com")
        #expect(settings.token == Self.token)
        // The system reads these names, so a rename stops the filter.
        #expect(URLFilterPIRSettings.configurationInfoKey == "NSPIRConfiguration")
        #expect(URLFilterPIRSettings.serverURLKey == "PIRServerURL")
        #expect(URLFilterPIRSettings.privacyPassIssuerURLKey == "PrivacyPassIssuerURL")
        #expect(URLFilterPIRSettings.tokenInfoKey == "WAURLFilterPIRToken")
    }
    
    @Test
    func `A PIR dictionary of another shape is not configured`() throws {
        let shapes: [Any] = ["https://pir.example.com", [URLFilterPIRSettings.serverURLKey: 1], [String: String]()]
        for shape in shapes {
            let host = try TemporaryBundle(info: [
                "CFBundleIdentifier": "com.example.host",
                URLFilterPIRSettings.configurationInfoKey: shape,
                URLFilterPIRSettings.tokenInfoKey: Self.token
            ])
            #expect(throws: URLFilterConfigurationError.pirNotConfigured) {
                _ = try URLFilterPIRSettings.resolve(in: host.bundle, allowsInsecureHTTP: false)
            }
        }
    }
    
    @Test
    func `A host without the keys is not configured`() {
        #expect(throws: URLFilterConfigurationError.pirNotConfigured) {
            _ = try URLFilterPIRSettings.resolve(in: TestBundle.unitTests, allowsInsecureHTTP: true)
        }
    }
    
    @Test
    func `The app's Info.plist carries every URL filter key, expanded`() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let bundleID = try #require(Bundle.main.bundleIdentifier)
        
        #expect(info[URLFilterConfigurationService.providerInfoKey] as? String == bundleID + ".urlfilter")
        // Empty in the committed xcconfig; a developer's local.xcconfig may fill them. Never unexpanded.
        let token = try #require(info[URLFilterPIRSettings.tokenInfoKey] as? String)
        #expect(!token.contains("$("))
        let pir = try #require(info[URLFilterPIRSettings.configurationInfoKey] as? [String: String])
        let server = try #require(pir[URLFilterPIRSettings.serverURLKey])
        #expect(!server.contains("$("))
        #expect(pir[URLFilterPIRSettings.privacyPassIssuerURLKey] == server)
        #expect(pir.count == 2)
        let group = try #require(info[URLFilterPolicyStore.appGroupInfoKey] as? String)
        #expect(!group.isEmpty)
        #expect(!group.contains("$("))
        #expect(group.hasSuffix(bundleID))
    }
    
    @Test
    func `Release rejects http by default and Debug allows it`() {
#if DEBUG
        #expect(URLFilterPIRSettings.defaultAllowsInsecureHTTP)
#else
        #expect(!URLFilterPIRSettings.defaultAllowsInsecureHTTP)
#endif
    }
}
