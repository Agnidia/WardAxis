//
//  ConsentStoreTests.swift
//
//  Created on 16.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

/// Trust boundary: TB2, the app's own container. The consent file is the only thing that turns a
/// protection on, so these tests pin the fail-closed reads (malformed, oversize, stale, linked or
/// non-regular files all read as no consent) and the private, atomic write.
@Suite("ConsentStore")
struct ConsentStoreTests {
    /// A temporary root that is deleted when the value goes away. The store directory is `Consent`
    /// below it and does not exist until a test creates it or the store writes.
    private final class Sandbox {
        let root: URL
        
        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: "WardAxisConsentTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        
        deinit {
            try? FileManager.default.removeItem(at: root)
        }
        
        var directory: URL {
            root.appending(path: "Consent", directoryHint: .isDirectory)
        }
        
        var file: URL {
            directory.appending(path: ConsentStore.fileName, directoryHint: .notDirectory)
        }
        
        var outside: URL {
            root.appending(path: "Outside", directoryHint: .isDirectory)
        }
        
        func makeStore() -> ConsentStore {
            ConsentStore(directoryURL: directory)
        }
        
        func createDirectory() throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        
        func mode(of url: URL) throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            return try #require(attributes[.posixPermissions] as? Int)
        }
        
        func fileType(of url: URL) throws -> FileAttributeType {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            return try #require(attributes[.type] as? FileAttributeType)
        }
        
        func exists(_ url: URL) -> Bool {
            (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))) != nil
        }
        
        var directoryEntries: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
        }
        
        /// Rewrites the store file through its JSON tree, so a test does not depend on how the
        /// document encodes its dictionary.
        func rewriteFile(
            strings: @escaping (String) -> String = { $0 },
            dictionary: (inout [String: Any]) -> Void = { _ in }
        ) throws {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
            let changed = Self.rewrite(object, strings: strings, dictionary: dictionary)
            try JSONSerialization.data(withJSONObject: changed).write(to: file)
        }
        
        private static func rewrite(_ value: Any, strings: (String) -> String, dictionary: (inout [String: Any]) -> Void) -> Any {
            if let text = value as? String {
                return strings(text)
            }
            if let object = value as? [String: Any] {
                var result: [String: Any] = [:]
                for (key, member) in object {
                    result[strings(key)] = rewrite(member, strings: strings, dictionary: dictionary)
                }
                dictionary(&result)
                return result
            }
            if let array = value as? [Any] {
                return array.map { rewrite($0, strings: strings, dictionary: dictionary) }
            }
            return value
        }
    }
    
    private static let allComponents = Set(ConsentComponent.allCases)
    
    // MARK: - Round trip
    
    @Test
    func `A granted component reads as consent and is listed`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        
        try await store.grant(.dnsProxy)
        
        #expect(await store.hasConsent(for: .dnsProxy))
        #expect(await store.granted() == [.dnsProxy])
        #expect(await !store.hasConsent(for: .networkFilter))
    }
    
    @Test
    func `A new store over the same directory reads the saved consent`() async throws {
        let sandbox = try Sandbox()
        try await sandbox.makeStore().grant(.urlFilter)
        
        let reopened = sandbox.makeStore()
        
        #expect(await reopened.hasConsent(for: .urlFilter))
    }
    
    @Test
    func `Granting two components keeps both`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        
        try await store.grant(.networkFilter)
        try await store.grant(.dnsProxy)
        
        #expect(await store.granted() == [.networkFilter, .dnsProxy])
    }
    
    @Test
    func `The file is private to its owner and the directory too`() async throws {
        let sandbox = try Sandbox()
        
        try await sandbox.makeStore().grant(.networkFilter)
        
        #expect(try sandbox.mode(of: sandbox.file) == 0o600)
        #expect(try sandbox.mode(of: sandbox.directory) == 0o700)
    }
    
    @Test
    func `An existing directory with a wider mode is tightened`() async throws {
        let sandbox = try Sandbox()
        try FileManager.default.createDirectory(at: sandbox.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        
        try await sandbox.makeStore().grant(.networkFilter)
        
        #expect(try sandbox.mode(of: sandbox.directory) == 0o700)
    }
    
    @Test
    func `A write leaves no temporary file behind`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        
        try await store.grant(.networkFilter)
        try await store.grant(.dnsProxy)
        
        #expect(sandbox.directoryEntries == [ConsentStore.fileName])
    }
    
    @Test
    func `The file stays within the size limit with every component granted`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        
        for component in ConsentComponent.allCases {
            try await store.grant(component)
        }
        
        let size = try Data(contentsOf: sandbox.file).count
        #expect(size <= ConsentStore.maximumFileSize)
        #expect(await store.granted() == Self.allComponents)
    }
    
    // MARK: - Withdraw
    
    @Test
    func `Withdrawing one of two components keeps the other`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        try await store.grant(.dnsProxy)
        
        try await store.withdraw(.networkFilter)
        
        #expect(await store.granted() == [.dnsProxy])
        #expect(sandbox.exists(sandbox.file))
    }
    
    @Test
    func `Withdrawing the last component deletes the file`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        
        try await store.withdraw(.networkFilter)
        
        #expect(!sandbox.exists(sandbox.file))
        #expect(await store.granted().isEmpty)
    }
    
    @Test
    func `Withdrawing without a file succeeds`() async throws {
        let sandbox = try Sandbox()
        
        try await sandbox.makeStore().withdraw(.networkFilter)
        
        #expect(!sandbox.exists(sandbox.file))
    }
    
    @Test
    func `Withdrawing a component that has no record leaves the file as it was`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        let before = try Data(contentsOf: sandbox.file)
        
        try await store.withdraw(.urlFilter)
        
        #expect(try Data(contentsOf: sandbox.file) == before)
    }
    
    @Test
    func `Withdrawing from an unreadable file removes it`() async throws {
        let sandbox = try Sandbox()
        try sandbox.createDirectory()
        try Data("not json".utf8).write(to: sandbox.file)
        
        try await sandbox.makeStore().withdraw(.networkFilter)
        
        #expect(!sandbox.exists(sandbox.file))
    }
    
    @Test
    func `A grant after the last withdrawal starts a new file without the old record`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        try await store.withdraw(.networkFilter)
        
        try await store.grant(.dnsProxy)
        
        #expect(await store.granted() == [.dnsProxy])
    }
    
    // MARK: - Reads that fail closed
    
    @Test
    func `A missing file reads as no consent`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        
        for component in ConsentComponent.allCases {
            #expect(await !store.hasConsent(for: component))
        }
        #expect(await store.granted().isEmpty)
    }
    
    @Test
    func `A file that is not JSON reads as no consent`() async throws {
        let sandbox = try Sandbox()
        try sandbox.createDirectory()
        try Data("{ this is not json".utf8).write(to: sandbox.file)
        
        #expect(await sandbox.makeStore().granted().isEmpty)
    }
    
    @Test
    func `An empty file reads as no consent`() async throws {
        let sandbox = try Sandbox()
        try sandbox.createDirectory()
        try Data().write(to: sandbox.file)
        
        #expect(await sandbox.makeStore().granted().isEmpty)
    }
    
    @Test
    func `Valid JSON of another shape reads as no consent`() async throws {
        let sandbox = try Sandbox()
        try sandbox.createDirectory()
        try Data("[]".utf8).write(to: sandbox.file)
        
        #expect(await sandbox.makeStore().granted().isEmpty)
    }
    
    @Test
    func `A document with an unknown schema version reads as no consent`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        try sandbox.rewriteFile(dictionary: { document in
            if document["schemaVersion"] != nil {
                document["schemaVersion"] = ConsentStore.schemaVersion + 1
            }
        })
        
        #expect(await store.granted().isEmpty)
    }
    
    @Test
    func `A record of an older copy revision reads as no consent`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        try sandbox.rewriteFile(dictionary: { record in
            if record["copyRevision"] != nil {
                record["copyRevision"] = 0
            }
        })
        
        #expect(await !store.hasConsent(for: .networkFilter))
        #expect(await store.granted().isEmpty)
    }
    
    @Test
    func `A stale record stays unread while a fresh grant of another component works`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.dnsProxy)
        try sandbox.rewriteFile(dictionary: { record in
            if record["copyRevision"] != nil {
                record["copyRevision"] = 0
            }
        })
        
        try await store.grant(.networkFilter)
        
        #expect(await store.granted() == [.networkFilter])
    }
    
    @Test
    func `A document with an unknown component key reads as no consent for every component`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        try sandbox.rewriteFile(strings: { $0 == ConsentComponent.networkFilter.rawValue ? "agentLoginItem" : $0 })
        
        for component in ConsentComponent.allCases {
            #expect(await !store.hasConsent(for: component))
        }
        #expect(await store.granted().isEmpty)
    }
    
    // MARK: - Size bound
    
    @Test
    func `A file over the size limit reads as no consent`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        let valid = try Data(contentsOf: sandbox.file)
        let padding = Data(repeating: UInt8(ascii: " "), count: ConsentStore.maximumFileSize + 1 - valid.count)
        try (valid + padding).write(to: sandbox.file)
        
        #expect(try Data(contentsOf: sandbox.file).count == ConsentStore.maximumFileSize + 1)
        #expect(await store.granted().isEmpty)
    }
    
    @Test
    func `A valid file of exactly the size limit still reads`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        let valid = try Data(contentsOf: sandbox.file)
        let padding = Data(repeating: UInt8(ascii: " "), count: ConsentStore.maximumFileSize - valid.count)
        try (valid + padding).write(to: sandbox.file)
        
        #expect(try Data(contentsOf: sandbox.file).count == ConsentStore.maximumFileSize)
        #expect(await store.hasConsent(for: .networkFilter))
    }
    
    // MARK: - File type
    
    @Test
    func `A symbolic link to a valid consent file is not followed`() async throws {
        let sandbox = try Sandbox()
        let other = ConsentStore(directoryURL: sandbox.outside)
        try await other.grant(.networkFilter)
        let target = sandbox.outside.appending(path: ConsentStore.fileName, directoryHint: .notDirectory)
        #expect(await other.hasConsent(for: .networkFilter))
        try sandbox.createDirectory()
        try FileManager.default.createSymbolicLink(at: sandbox.file, withDestinationURL: target)
        let store = sandbox.makeStore()
        
        #expect(await !store.hasConsent(for: .networkFilter))
        #expect(await store.granted().isEmpty)
    }
    
    @Test
    func `A grant replaces a symbolic link and leaves its target unchanged`() async throws {
        let sandbox = try Sandbox()
        let other = ConsentStore(directoryURL: sandbox.outside)
        try await other.grant(.networkFilter)
        let target = sandbox.outside.appending(path: ConsentStore.fileName, directoryHint: .notDirectory)
        let targetBefore = try Data(contentsOf: target)
        try sandbox.createDirectory()
        try FileManager.default.createSymbolicLink(at: sandbox.file, withDestinationURL: target)
        let store = sandbox.makeStore()
        
        try await store.grant(.dnsProxy)
        
        #expect(try sandbox.fileType(of: sandbox.file) == .typeRegular)
        #expect(try Data(contentsOf: target) == targetBefore)
        #expect(await store.granted() == [.dnsProxy])
        #expect(await other.granted() == [.networkFilter])
    }
    
    @Test
    func `A grant over a dangling link does not create the link target`() async throws {
        let sandbox = try Sandbox()
        let target = sandbox.root.appending(path: "planted.json", directoryHint: .notDirectory)
        try sandbox.createDirectory()
        try FileManager.default.createSymbolicLink(at: sandbox.file, withDestinationURL: target)
        
        try await sandbox.makeStore().grant(.networkFilter)
        
        #expect(!sandbox.exists(target))
        #expect(try sandbox.fileType(of: sandbox.file) == .typeRegular)
    }
    
    @Test
    func `A directory at the file path reads as no consent and a grant fails without a leftover`() async throws {
        let sandbox = try Sandbox()
        try FileManager.default.createDirectory(at: sandbox.file, withIntermediateDirectories: true)
        let store = sandbox.makeStore()
        
        #expect(await store.granted().isEmpty)
        await #expect(throws: ConsentError.writeFailed) {
            try await store.grant(.networkFilter)
        }
        #expect(await store.granted().isEmpty)
        #expect(sandbox.directoryEntries == [ConsentStore.fileName])
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A FIFO at the file path reads as no consent and does not block`() async throws {
        let sandbox = try Sandbox()
        try sandbox.createDirectory()
        #expect(mkfifo(sandbox.file.path(percentEncoded: false), 0o600) == 0)
        
        let store = sandbox.makeStore()
        
        #expect(await store.granted().isEmpty)
        #expect(await !store.hasConsent(for: .networkFilter))
    }
    
    // MARK: - No storage
    
    @Test
    func `A store without a directory reads as no consent`() async {
        let store = ConsentStore(directoryURL: nil)
        
        for component in ConsentComponent.allCases {
            #expect(await !store.hasConsent(for: component))
        }
        #expect(await store.granted().isEmpty)
    }
    
    @Test
    func `A store without a directory refuses a grant`() async {
        let store = ConsentStore(directoryURL: nil)
        
        await #expect(throws: ConsentError.storageUnavailable) {
            try await store.grant(.networkFilter)
        }
        #expect(await !store.hasConsent(for: .networkFilter))
    }
    
    @Test
    func `A store without a directory reports a withdrawal it cannot make`() async {
        let store = ConsentStore(directoryURL: nil)
        
        await #expect(throws: ConsentError.storageUnavailable) {
            try await store.withdraw(.networkFilter)
        }
    }
    
    @Test
    func `The consent directory is kept out of backups`() async throws {
        let sandbox = try Sandbox()
        try await sandbox.makeStore().grant(.networkFilter)
        
        let values = try sandbox.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }
    
    @Test
    func `The records are a keyed object, one key per component`() async throws {
        let sandbox = try Sandbox()
        try await sandbox.makeStore().grant(.urlFilter)
        
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: sandbox.file)) as? [String: Any])
        let records = try #require(object["records"] as? [String: Any])
        #expect(Set(records.keys) == ["urlFilter"])
    }
    
    @Test
    func `A withdrawal that cannot change the file is reported`() async throws {
        let sandbox = try Sandbox()
        let store = sandbox.makeStore()
        try await store.grant(.networkFilter)
        try await store.grant(.dnsProxy)
        // An immutable file can be neither replaced nor deleted, so the store has no safe direction left.
        let path = sandbox.file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
        
        await #expect(throws: ConsentError.removeFailed) {
            try await store.withdraw(.networkFilter)
        }
    }
    
    // MARK: - Live directory
    
    @Test(arguments: [nil, "", "..", ".", "a/b", "../x", "/abs", ".hidden", "a b", String(repeating: "a", count: 256)] as [String?])
    func `A missing or unsafe bundle identifier gets no directory`(identifier: String?) {
        #expect(ConsentStore.liveDirectory(bundleIdentifier: identifier) == nil)
    }
    
    @Test
    func `A bundle identifier gets its own Consent directory`() throws {
        let directory = try #require(ConsentStore.liveDirectory(bundleIdentifier: "com.agnidia.wardaxis"))
        
        #expect(directory.lastPathComponent == "Consent")
        #expect(directory.deletingLastPathComponent().lastPathComponent == "com.agnidia.wardaxis")
        #expect(directory.path(percentEncoded: false).contains("/com.agnidia.wardaxis/Consent"))
    }
    
    @Test
    func `Two bundle identifiers never share a directory`() throws {
        let first = try #require(ConsentStore.liveDirectory(bundleIdentifier: "com.agnidia.wardaxis"))
        let second = try #require(ConsentStore.liveDirectory(bundleIdentifier: "com.agnidia.wardaxis.lab"))
        
        #expect(first != second)
    }
    
    @Test
    func `The constants pin the file contract`() {
        #expect(ConsentStore.fileName == "consent.json")
        #expect(ConsentStore.schemaVersion == 1)
        #expect(ConsentStore.maximumFileSize == 4096)
    }
}
