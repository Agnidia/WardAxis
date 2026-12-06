//
//  SystemExtensionIdentifierTests.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

@Suite("System extension identifier")
struct SystemExtensionIdentifierTests {
    private let host = "com.agnidia.wardaxis"
    
    @Test
    func `The host Info.plist names the NetworkFilter extension under the app ID`() throws {
        let identifier = try SystemExtensionIdentifier.resolve(in: .main, component: .networkFilter)
        
        #expect(identifier == "com.agnidia.wardaxis.networkfilter")
    }
    
    @Test
    func `The host Info.plist names the DNSProxy extension under the app ID`() throws {
        let identifier = try SystemExtensionIdentifier.resolve(in: .main, component: .dnsProxy)
        
        #expect(identifier == "com.agnidia.wardaxis.dnsproxy")
    }
    
    @Test
    func `The two components never resolve to each other's ID`() throws {
        let filter = try SystemExtensionIdentifier.resolve(in: .main, component: .networkFilter)
        let proxy = try SystemExtensionIdentifier.resolve(in: .main, component: .dnsProxy)
        
        #expect(filter != proxy)
        #expect(SystemExtensionComponent.networkFilter.infoPlistKey != SystemExtensionComponent.dnsProxy.infoPlistKey)
    }
    
    @Test(arguments: SystemExtensionComponent.allCases)
    func `A bundle without the component's key refuses it`(component: SystemExtensionComponent) throws {
        let host = try TemporaryBundle(info: ["CFBundleIdentifier": "com.agnidia.wardaxis"])
        
        #expect(throws: SystemExtensionError.invalidIdentifier) {
            try SystemExtensionIdentifier.resolve(in: host.bundle, component: component)
        }
    }
    
    @Test
    func `A component never falls back to the other component's key`() throws {
        let filterOnly = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.agnidia.wardaxis",
            SystemExtensionComponent.networkFilter.infoPlistKey: "com.agnidia.wardaxis.networkfilter"
        ])
        let proxyOnly = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.agnidia.wardaxis",
            SystemExtensionComponent.dnsProxy.infoPlistKey: "com.agnidia.wardaxis.dnsproxy"
        ])
        
        #expect(try SystemExtensionIdentifier.resolve(in: filterOnly.bundle, component: .networkFilter) == "com.agnidia.wardaxis.networkfilter")
        #expect(throws: SystemExtensionError.invalidIdentifier) {
            try SystemExtensionIdentifier.resolve(in: filterOnly.bundle, component: .dnsProxy)
        }
        #expect(try SystemExtensionIdentifier.resolve(in: proxyOnly.bundle, component: .dnsProxy) == "com.agnidia.wardaxis.dnsproxy")
        #expect(throws: SystemExtensionError.invalidIdentifier) {
            try SystemExtensionIdentifier.resolve(in: proxyOnly.bundle, component: .networkFilter)
        }
    }
    
    @Test(arguments: [
        "$(DNS_PROXY_BUNDLE_ID)",
        "",
        "com.evil.dnsproxy",
        "com.agnidia.wardaxis",
        "com.agnidia.wardaxis.dnsproxy.nested",
        "com.agnidia.wardaxis.dns proxy"
    ])
    func `A malformed or foreign DNSProxy key refuses the component`(rawValue: String) throws {
        let host = try TemporaryBundle(info: [
            "CFBundleIdentifier": "com.agnidia.wardaxis",
            SystemExtensionComponent.dnsProxy.infoPlistKey: rawValue
        ])
        
        #expect(throws: SystemExtensionError.invalidIdentifier) {
            try SystemExtensionIdentifier.resolve(in: host.bundle, component: .dnsProxy)
        }
    }
    
    @Test
    func `A DNSProxy key that is not a string refuses the component`() throws {
        let host = try TemporaryBundle(info: ["CFBundleIdentifier": "com.agnidia.wardaxis"])
        
        #expect(throws: SystemExtensionError.invalidIdentifier) {
            try SystemExtensionIdentifier.resolve(rawValue: nil, hostBundleID: host.bundle.bundleIdentifier)
        }
    }
    
    @Test
    func `A direct child of the host ID resolves`() throws {
        #expect(try SystemExtensionIdentifier.resolve(rawValue: "\(host).networkfilter", hostBundleID: host) == "\(host).networkfilter")
        #expect(try SystemExtensionIdentifier.resolve(rawValue: "\(host).network-filter2", hostBundleID: host) == "\(host).network-filter2")
    }
    
    @Test(arguments: [
        nil,
        "",
        "$(NETWORK_FILTER_BUNDLE_ID)",
        "com.agnidia.wardaxis.$(SUFFIX)",
        "com.agnidia.wardaxis",
        "com.agnidia.wardaxis.",
        "com.agnidia.wardaxisevil.networkfilter",
        "com.example.wardaxis.networkfilter",
        "com.agnidia.wardaxis.networkfilter.nested",
        "com.agnidia.wardaxis.network filter",
        "com.agnidia.wardaxis.network/filter",
        "com.agnidia.wardaxis.netwörkfilter",
        "com.agnidia.wardaxis.networkfilter\u{0}",
        "com.agnidia.wardaxis." + String(repeating: "a", count: 300)
    ] as [String?])
    func `A malformed or foreign identifier fails closed`(rawValue: String?) {
        #expect(throws: SystemExtensionError.invalidIdentifier) {
            try SystemExtensionIdentifier.resolve(rawValue: rawValue, hostBundleID: host)
        }
    }
    
    @Test(arguments: [nil, ""] as [String?])
    func `A missing host bundle ID fails closed`(hostBundleID: String?) {
        #expect(throws: SystemExtensionError.invalidIdentifier) {
            try SystemExtensionIdentifier.resolve(rawValue: ".networkfilter", hostBundleID: hostBundleID)
        }
    }
}
