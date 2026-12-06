//
//  ConfigurationCacheTests.swift
//
//  Created on 13.10.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisManagementTestSupport
@testable import WardAxisManagement

@Suite("FileConfigurationCache")
struct ConfigurationCacheTests {
    private static let sample = ManagedConfiguration(
        version: 43,
        values: [
            "theme": .string("dark"),
            "maxItems": .integer(25),
            "ratio": .number(0.75),
            "beta": .bool(true),
            "legacy": .null,
            "tags": .array([.string("a"), .integer(1)]),
            "limits": .object(["daily": .integer(5)])
        ]
    )
    
    /// A cache in a fresh throwaway directory, removed by `cleanUp()`.
    private struct Sandbox {
        let root = makeTemporaryDirectory("ConfigurationCacheTests")
        
        var cache: FileConfigurationCache {
            FileConfigurationCache(directory: root.appending(path: FileConfigurationCache.directoryName, directoryHint: .isDirectory))
        }
        
        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
        }
    }
    
    @Test
    func `A saved configuration loads back unchanged`() async throws {
        let sandbox = Sandbox()
        defer { sandbox.cleanUp() }
        
        try await sandbox.cache.save(Self.sample)
        
        #expect(await sandbox.cache.load() == Self.sample)
    }
    
    @Test
    func `A missing file loads as nil`() async {
        let sandbox = Sandbox()
        defer { sandbox.cleanUp() }
        
        #expect(await sandbox.cache.load() == nil)
    }

#if canImport(Darwin)
    /// Protection classes and backup exclusion exist only on Apple file systems.
    @Test
    func `The file has the until-first-unlock protection class and its folder is excluded from backup`() async throws {
        let sandbox = Sandbox()
        defer { sandbox.cleanUp() }
        let cache = sandbox.cache
        
        try await cache.save(Self.sample)
        
        let protection = try cache.fileURL.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
        // Volumes without data protection (macOS, the simulator) report no class.
        if let protection {
            #expect(protection == .completeUntilFirstUserAuthentication)
        }
        let backup = try cache.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(backup.isExcludedFromBackup == true)
    }
#endif

    @Test
    func `The file holds only the schema, the version and the values: no token material`() async throws {
        let sandbox = Sandbox()
        defer { sandbox.cleanUp() }
        let cache = sandbox.cache
        
        try await cache.save(Self.sample)
        
        let data = try Data(contentsOf: cache.fileURL)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.localizedCaseInsensitiveContains("bearer"))
        #expect(!text.localizedCaseInsensitiveContains("token"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["schema", "version", "values"])
    }
    
    @Test(arguments: [
        "not json",
        #"{"schema":\#(FileConfigurationCache.schemaVersion),"version":"forty"}"#,
        #"{"schema":\#(FileConfigurationCache.schemaVersion + 1),"version":43,"values":{}}"#
    ])
    func `A corrupt file is deleted and loads as nil`(contents: String) async throws {
        let sandbox = Sandbox()
        defer { sandbox.cleanUp() }
        let cache = sandbox.cache
        try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: cache.fileURL)
        
        #expect(await cache.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: cache.fileURL.path(percentEncoded: false)))
    }
    
    @Test
    func `A cache file nested past the depth limit, or with too many entries, loads as absent and is deleted`() async throws {
        // The envelope and `values` take two levels, so this nest is one past the limit.
        let deep = String(repeating: "[", count: ConfigurationLimits.maximumNestingDepth - 1)
            + String(repeating: "]", count: ConfigurationLimits.maximumNestingDepth - 1)
        let pairs = (0...ConfigurationLimits.maximumEntryCount).map { #""k\#($0)":1"# }.joined(separator: ",")
        for contents in [
            #"{"schema":\#(FileConfigurationCache.schemaVersion),"version":1,"values":{"deep":\#(deep)}}"#,
            #"{"schema":\#(FileConfigurationCache.schemaVersion),"version":1,"values":{\#(pairs)}}"#
        ] {
            let sandbox = Sandbox()
            defer { sandbox.cleanUp() }
            let cache = sandbox.cache
            try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: cache.fileURL)
            
            #expect(await cache.load() == nil)
            #expect(!FileManager.default.fileExists(atPath: cache.fileURL.path(percentEncoded: false)))
        }
    }
    
    @Test
    func `A cache file in UTF-16 or UTF-32, with an unchecked Unicode escape, a NUL byte, or over the size limit, loads as absent and is deleted`() async throws {
        let oversized = Data(#"{"schema":\#(FileConfigurationCache.schemaVersion),"version":1,"values":{"s":"\#(String(repeating: "x", count: ConfigurationLimits.maximumMessageSize))"}}"#.utf8)
        let payloads = HostilePayloads.all(envelope: #""schema":\#(FileConfigurationCache.schemaVersion),"version":1"#) + [("oversized", oversized)]
        for payload in payloads {
            let sandbox = Sandbox()
            defer { sandbox.cleanUp() }
            let cache = sandbox.cache
            try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
            try payload.data.write(to: cache.fileURL)
            
            #expect(await cache.load() == nil, "\(payload.name)")
            #expect(!FileManager.default.fileExists(atPath: cache.fileURL.path(percentEncoded: false)), "\(payload.name)")
        }
    }
    
    @Test
    func `Delete removes the file, and deleting a missing file succeeds`() async throws {
        let sandbox = Sandbox()
        defer { sandbox.cleanUp() }
        let cache = sandbox.cache
        try await cache.save(Self.sample)
        
        try await cache.delete()
        try await cache.delete()
        
        #expect(!FileManager.default.fileExists(atPath: cache.fileURL.path(percentEncoded: false)))
        #expect(await cache.load() == nil)
    }
    
    @Test
    func `The live cache sits in a folder named by the bundle identifier`() throws {
        let base = URL(filePath: "/tmp/base", directoryHint: .isDirectory)
        
        let cache = try #require(FileConfigurationCache.live(in: base, bundleIdentifier: "com.agnidia.example") as? FileConfigurationCache)
        
        #expect(cache.fileURL.path(percentEncoded: false) == "/tmp/base/com.agnidia.example/Configuration/configuration.json")
    }
    
    @Test(arguments: [nil, "", "..", "a/b", "com.app/../x"])
    func `A missing or unsafe bundle identifier gets a cache that keeps nothing`(identifier: String?) {
        let base = URL(filePath: "/tmp/base", directoryHint: .isDirectory)
        
        #expect(FileConfigurationCache.live(in: base, bundleIdentifier: identifier) is NoConfigurationCache)
    }
}
