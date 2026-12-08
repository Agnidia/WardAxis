//
//  DNSPolicyStoreTests.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxisDNSPolicy
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A fresh directory for one test, removed when the test ends. The store's own directory is a
/// child of it, so a test also sees the store create it.
final class StoreSandbox: Sendable {
    let root: URL
    let directory: URL
    let fileURL: URL
    
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("wardaxis-dnsstore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        directory = root.appendingPathComponent("Application Support", isDirectory: true)
        fileURL = directory.appendingPathComponent("dnsproxy-policy.json")
    }
    
    deinit {
        try? FileManager.default.removeItem(at: root)
    }
    
    var store: DNSPolicyStore {
        DNSPolicyStore(fileURL: fileURL)
    }
    
    /// A store whose temporary file name is over the file system's name limit while its own name is
    /// within it: every save fails, and the file itself can still be opened.
    var storeThatCannotSave: DNSPolicyStore {
        DNSPolicyStore(fileURL: directory.appendingPathComponent(String(repeating: "a", count: 220) + ".json"))
    }
    
    /// Puts `bytes` where the store looks, as a file another process left.
    func plant(_ bytes: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: fileURL)
    }
    
    var entries: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.sorted() ?? []
    }
    
    func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require((attributes[.posixPermissions] as? NSNumber)?.intValue)
    }
}

@Suite("DNS policy store")
struct DNSPolicyStoreTests {
    private let document = Data(#"{"stored":"policy"}"#.utf8)
    
    // MARK: - Load
    
    @Test
    func `No file reads as none, so a first start runs the baseline`() throws {
        let sandbox = try StoreSandbox()
        
        #expect(sandbox.store.load() == .none)
    }
    
    @Test
    func `A saved document is read back byte for byte`() throws {
        let sandbox = try StoreSandbox()
        
        try sandbox.store.save(document)
        
        #expect(sandbox.store.load() == .document(.document(document)))
    }
    
    @Test
    func `A file at the size bound is read`() throws {
        let sandbox = try StoreSandbox()
        let atBound = Data(repeating: 0x20, count: DNSPolicyStore.maximumSize)
        try sandbox.plant(atBound)
        
        #expect(sandbox.store.load() == .document(.document(atBound)))
    }
    
    @Test
    func `A file one byte over the bound is unreadable and is not read into memory as a document`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.plant(Data(repeating: 0x20, count: DNSPolicyStore.maximumSize + 1))
        
        #expect(sandbox.store.load() == .unreadable)
    }
    
    @Test
    func `A very large file is unreadable`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.plant(Data(repeating: 0x20, count: DNSPolicyStore.maximumSize * 40))
        
        #expect(sandbox.store.load() == .unreadable)
    }
    
    @Test
    func `An empty file is unreadable, never none, so it cannot open the lookups`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.plant(Data())
        
        #expect(sandbox.store.load() == .unreadable)
    }
    
    @Test
    func `A directory where the file should be is unreadable`() throws {
        let sandbox = try StoreSandbox()
        try FileManager.default.createDirectory(at: sandbox.fileURL, withIntermediateDirectories: true)
        
        #expect(sandbox.store.load() == .unreadable)
    }
    
    @Test
    func `A symbolic link in place of the file is unreadable, even to a valid document`() throws {
        let sandbox = try StoreSandbox()
        let target = sandbox.root.appendingPathComponent("elsewhere.json")
        try document.write(to: target)
        try FileManager.default.createDirectory(at: sandbox.directory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sandbox.fileURL, withDestinationURL: target)
        
        #expect(sandbox.store.load() == .unreadable)
    }
    
    @Test(.enabled(if: getuid() != 0))
    func `A file in a directory that cannot be searched is unreadable, not none`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.store.save(document)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sandbox.directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.directory.path) }
        
        #expect(sandbox.store.load() == .unreadable)
    }
    
    @Test(.enabled(if: getuid() != 0))
    func `A removal that fails for any reason but a missing file throws`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.store.save(document)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sandbox.directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.directory.path) }
        
        #expect(throws: DNSPolicyStore.Failure.io) { try sandbox.store.remove() }
    }
    
    @Test
    func `A path below a regular file reads as none, since nothing can be stored there`() throws {
        let sandbox = try StoreSandbox()
        try Data("blocker".utf8).write(to: sandbox.directory)
        
        #expect(sandbox.store.load() == .none)
    }
    
    @Test
    func `A store with no location is unreadable and stores nothing, so a provider with no container fails closed`() {
        let store = DNSPolicyStore(fileURL: nil)
        
        #expect(store.load() == .unreadable)
        #expect(throws: DNSPolicyStore.Failure.unavailable) { try store.save(Data("x".utf8)) }
        #expect(throws: DNSPolicyStore.Failure.unavailable) { try store.remove() }
    }
    
    // MARK: - Save
    
    @Test
    func `Saving creates the directory with mode 0700 and the file with mode 0600`() throws {
        let sandbox = try StoreSandbox()
        
        try sandbox.store.save(document)
        
        #expect(try sandbox.permissions(of: sandbox.directory) == 0o700)
        #expect(try sandbox.permissions(of: sandbox.fileURL) == 0o600)
    }
    
    @Test
    func `A directory that exists with wider permissions is set to mode 0700 by a save`() throws {
        let sandbox = try StoreSandbox()
        try FileManager.default.createDirectory(at: sandbox.directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.directory.path)
        
        try sandbox.store.save(document)
        
        #expect(try sandbox.permissions(of: sandbox.directory) == 0o700)
    }
    
    @Test
    func `A save that cannot create its temporary file fails as io and leaves nothing behind`() throws {
        let sandbox = try StoreSandbox()
        
        #expect(throws: DNSPolicyStore.Failure.io) { try sandbox.storeThatCannotSave.save(document) }
        
        #expect(sandbox.entries.isEmpty)
    }
    
    @Test
    func `Truncating leaves an empty file that reads as unreadable, and creates it when missing`() throws {
        let sandbox = try StoreSandbox()
        
        try sandbox.store.truncate()
        
        #expect(sandbox.store.load() == .unreadable)
        #expect(try sandbox.permissions(of: sandbox.fileURL) == 0o600)
        try sandbox.store.save(document)
        try sandbox.store.truncate()
        #expect(sandbox.store.load() == .unreadable)
        #expect(sandbox.entries == ["dnsproxy-policy.json"])
    }
    
    @Test
    func `A store with no location cannot truncate`() {
        #expect(throws: DNSPolicyStore.Failure.unavailable) { try DNSPolicyStore(fileURL: nil).truncate() }
    }
    
    @Test
    func `Saving over a file with other permissions leaves mode 0600`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.plant(Data("old".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sandbox.fileURL.path)
        
        try sandbox.store.save(document)
        
        #expect(try sandbox.permissions(of: sandbox.fileURL) == 0o600)
    }
    
    @Test
    func `A second save replaces the first and leaves no temporary file`() throws {
        let sandbox = try StoreSandbox()
        let newer = Data(#"{"stored":"newer"}"#.utf8)
        
        try sandbox.store.save(document)
        try sandbox.store.save(newer)
        
        #expect(sandbox.store.load() == .document(.document(newer)))
        #expect(sandbox.entries == ["dnsproxy-policy.json"])
    }
    
    @Test
    func `A save of the same bytes twice is harmless`() throws {
        let sandbox = try StoreSandbox()
        
        try sandbox.store.save(document)
        try sandbox.store.save(document)
        
        #expect(sandbox.store.load() == .document(.document(document)))
    }
    
    @Test
    func `An empty save is refused and leaves the stored document alone`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.store.save(document)
        
        #expect(throws: DNSPolicyStore.Failure.empty) { try sandbox.store.save(Data()) }
        
        #expect(sandbox.store.load() == .document(.document(document)))
    }
    
    @Test
    func `An oversize save is refused and leaves the stored document alone`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.store.save(document)
        
        #expect(throws: DNSPolicyStore.Failure.tooLarge) {
            try sandbox.store.save(Data(repeating: 0x20, count: DNSPolicyStore.maximumSize + 1))
        }
        
        #expect(sandbox.store.load() == .document(.document(document)))
        #expect(sandbox.entries == ["dnsproxy-policy.json"])
    }
    
    @Test
    func `A save whose directory cannot be made fails as io and stores nothing`() throws {
        let sandbox = try StoreSandbox()
        // A file where the directory should be, so the directory cannot be created.
        try Data("blocker".utf8).write(to: sandbox.directory)
        
        #expect(throws: DNSPolicyStore.Failure.io) { try sandbox.store.save(document) }
        
        #expect(sandbox.store.load() == .none)
    }
    
    // MARK: - Remove
    
    @Test
    func `Removing deletes the file, and removing again is success`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.store.save(document)
        
        try sandbox.store.remove()
        try sandbox.store.remove()
        
        #expect(sandbox.store.load() == .none)
    }
    
    @Test
    func `Removing with no file and no directory is success`() throws {
        let sandbox = try StoreSandbox()
        
        try sandbox.store.remove()
        
        #expect(sandbox.store.load() == .none)
    }
    
    @Test
    func `The bound is the schema's document bound`() {
        #expect(DNSPolicyStore.maximumSize == SchemaLimits.maximumDocumentSize)
    }
}
