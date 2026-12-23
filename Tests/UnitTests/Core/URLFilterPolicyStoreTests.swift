//
//  URLFilterPolicyStoreTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxis

/// Trust boundary: TB2. The store is the one writer of the file the URLFilter extension reads from the
/// App Group container, so these tests pin who can read it, that it never appears half written, and
/// that nothing above the schema limit reaches the disk.
@Suite("URL filter policy store")
struct URLFilterPolicyStoreTests {
    /// A container directory that is deleted when the value goes away.
    private final class Container {
        let url: URL
        
        init() throws {
            url = FileManager.default.temporaryDirectory.appending(path: "WardAxisStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        
        deinit {
            try? FileManager.default.removeItem(at: url)
        }
        
        var directory: URL {
            url.appending(path: URLFilterPolicyLocation.directoryName, directoryHint: .isDirectory)
        }
        
        var file: URL {
            URLFilterPolicyLocation.fileURL(inContainer: url)
        }
        
        var marker: URL {
            URLFilterPolicyLocation.withdrawalURL(inContainer: url)
        }
        
        /// What the Safari extension makes of the marker.
        var isWithdrawn: Bool {
            URLFilterPolicyLocation.isWithdrawn(at: marker)
        }
        
        func type(of url: URL) throws -> FileAttributeType? {
            try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.type] as? FileAttributeType
        }
        
        func mode(of url: URL) throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            return try #require(attributes[.posixPermissions] as? Int)
        }
        
        var directoryEntries: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
        }
    }
    
    private static let document = Data(#"{"schema":"policy"}"#.utf8)
    
    // MARK: - Location
    
    @Test
    func `The file sits where the extension reads it`() throws {
        let container = try Container()
        
        try URLFilterPolicyStore(containerURL: container.url).write(Self.document)
        
        #expect(URLFilterPolicyLocation.directoryName == "URLFilter")
        #expect(URLFilterPolicyLocation.fileName == "policy.json")
        #expect(try Data(contentsOf: container.file) == Self.document)
        #expect(container.file.path(percentEncoded: false).hasSuffix("/URLFilter/policy.json"))
    }
    
    // MARK: - Modes
    
    @Test
    func `The file is readable by its owner only and the directory is private`() throws {
        let container = try Container()
        
        try URLFilterPolicyStore(containerURL: container.url).write(Self.document)
        
        #expect(try container.mode(of: container.file) == 0o600)
        #expect(try container.mode(of: container.directory) == 0o700)
    }
    
    @Test
    func `A directory that exists with a wider mode is made private`() throws {
        let container = try Container()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        
        try URLFilterPolicyStore(containerURL: container.url).write(Self.document)
        
        #expect(try container.mode(of: container.directory) == 0o700)
    }
    
    @Test
    func `A replaced file keeps the private mode, whatever the old one was`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: container.file.path(percentEncoded: false))
        
        try store.write(Data(#"{"schema":"other"}"#.utf8))
        
        #expect(try container.mode(of: container.file) == 0o600)
    }
    
    @Test
    func `The same document again repairs a wider mode without rewriting`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: container.file.path(percentEncoded: false))
        
        let changed = try store.write(Self.document)
        
        #expect(!changed)
        #expect(try container.mode(of: container.file) == 0o600)
    }
    
    // MARK: - Change report
    
    @Test
    func `A first write and a different document report a change, the same document does not`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        
        #expect(try store.write(Self.document))
        #expect(try !store.write(Self.document))
        #expect(try store.write(Data(#"{"schema":"other"}"#.utf8)))
        #expect(try Data(contentsOf: container.file) == Data(#"{"schema":"other"}"#.utf8))
    }
    
    // MARK: - Atomic replacement
    
    @Test
    func `A write leaves no temporary file behind`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        
        try store.write(Self.document)
        try store.write(Data(#"{"schema":"second"}"#.utf8))
        try store.write(Data(#"{"schema":"third"}"#.utf8))
        
        #expect(container.directoryEntries == [URLFilterPolicyLocation.fileName])
    }
    
    /// Shared between the writer and the reader of one test.
    private final class Observation: @unchecked Sendable {
        private let lock = NSLock()
        private var _done = false
        private var _unexpected = 0
        private var _reads = 0
        
        var done: Bool {
            lock.withLock { _done }
        }
        
        var unexpected: Int {
            lock.withLock { _unexpected }
        }
        
        var reads: Int {
            lock.withLock { _reads }
        }
        
        func finish() {
            lock.withLock { _done = true }
        }
        
        func record(isExpected: Bool) {
            lock.withLock {
                _reads += 1
                if !isExpected {
                    _unexpected += 1
                }
            }
        }
    }
    
    @Test
    func `A reader sees the old document or the new one, never a mix or a missing file`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        let first = Data(repeating: 0x61, count: 60_000)
        let second = Data(repeating: 0x62, count: 60_000)
        try store.write(first)
        let observation = Observation()
        let file = container.file
        
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            while !observation.done {
                let read = try? Data(contentsOf: file)
                observation.record(isExpected: read == first || read == second)
            }
        }
        // The writer starts only once the reader runs, so the two overlap.
        while observation.reads == 0 {
            usleep(100)
        }
        for round in 0..<150 {
            _ = try? store.write(round.isMultiple(of: 2) ? second : first)
        }
        observation.finish()
        group.wait()
        
        #expect(observation.reads > 0)
        #expect(observation.unexpected == 0)
    }
    
    // MARK: - Bounds
    
    @Test
    func `A document at the schema limit is stored`() throws {
        let container = try Container()
        let atLimit = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize)
        
        #expect(try URLFilterPolicyStore(containerURL: container.url).write(atLimit))
        #expect(try Data(contentsOf: container.file).count == SchemaLimits.maximumDocumentSize)
    }
    
    @Test
    func `A document above the schema limit is refused before the disk`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        let over = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1)
        
        #expect(throws: URLFilterPolicyStoreError.tooLarge) {
            try store.write(over)
        }
        
        #expect(!FileManager.default.fileExists(atPath: container.directory.path(percentEncoded: false)))
    }
    
    @Test
    func `A refused oversize document leaves the stored one in force`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        
        #expect(throws: URLFilterPolicyStoreError.tooLarge) {
            try store.write(Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1))
        }
        
        #expect(try Data(contentsOf: container.file) == Self.document)
    }
    
    @Test
    func `An oversize file planted by another writer is replaced, not read`() throws {
        let container = try Container()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        try Data(repeating: 0x7A, count: SchemaLimits.maximumDocumentSize + 1).write(to: container.file)
        
        let changed = try URLFilterPolicyStore(containerURL: container.url).write(Self.document)
        
        #expect(changed)
        #expect(try Data(contentsOf: container.file) == Self.document)
    }
    
    // MARK: - Planted paths
    
    /// The path is writable by any member of the group, so a link or a FIFO can sit where the file belongs.
    @Test
    func `A symbolic link at the path is replaced, and what it pointed to is never touched`() throws {
        let container = try Container()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        let victim = container.url.appending(path: "victim.txt")
        try Self.document.write(to: victim)
        try FileManager.default.createSymbolicLink(at: container.file, withDestinationURL: victim)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: victim.path(percentEncoded: false))
        
        // The link points at a file with the very bytes to store: read through the link, this would be "unchanged".
        let changed = try URLFilterPolicyStore(containerURL: container.url).write(Self.document)
        
        #expect(changed)
        let type = try FileManager.default.attributesOfItem(atPath: container.file.path(percentEncoded: false))[.type] as? FileAttributeType
        #expect(type == .typeRegular)
        #expect(try container.mode(of: victim) == 0o644)
        #expect(try Data(contentsOf: victim) == Self.document)
    }
    
    @Test
    func `A symbolic link to other bytes is replaced and the target keeps them`() throws {
        let container = try Container()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        let victim = container.url.appending(path: "victim.txt")
        let victimBytes = Data("not a policy".utf8)
        try victimBytes.write(to: victim)
        try FileManager.default.createSymbolicLink(at: container.file, withDestinationURL: victim)
        
        try URLFilterPolicyStore(containerURL: container.url).write(Self.document)
        
        #expect(try Data(contentsOf: victim) == victimBytes)
        #expect(try Data(contentsOf: container.file) == Self.document)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A FIFO at the path neither hangs the write nor survives it`() throws {
        let container = try Container()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        #expect(mkfifo(container.file.path(percentEncoded: false), 0o600) == 0)
        
        let changed = try URLFilterPolicyStore(containerURL: container.url).write(Self.document)
        
        #expect(changed)
        #expect(try Data(contentsOf: container.file) == Self.document)
    }
    
    // MARK: - Removal
    
    @Test
    func `A removal deletes the file and reports the change`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        
        #expect(try store.remove())
        
        #expect(!FileManager.default.fileExists(atPath: container.file.path(percentEncoded: false)))
    }
    
    @Test
    func `Removing a file that is not there is no change and no error, and leaves the withdrawal marker`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        
        #expect(try !store.remove())
        #expect(container.directoryEntries == [URLFilterPolicyLocation.withdrawalFileName])
    }
    
    @Test
    func `A removal takes a link away and leaves its target`() throws {
        let container = try Container()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        let victim = container.url.appending(path: "victim.txt")
        try Self.document.write(to: victim)
        try FileManager.default.createSymbolicLink(at: container.file, withDestinationURL: victim)
        
        #expect(try URLFilterPolicyStore(containerURL: container.url).remove())
        
        #expect(try Data(contentsOf: victim) == Self.document)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: container.file.path(percentEncoded: false))) == nil)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A removal takes a FIFO away without opening it`() throws {
        let container = try Container()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        #expect(mkfifo(container.file.path(percentEncoded: false), 0o600) == 0)
        
        #expect(try URLFilterPolicyStore(containerURL: container.url).remove())
        
        #expect(!FileManager.default.fileExists(atPath: container.file.path(percentEncoded: false)))
    }
    
    // MARK: - Withdrawal marker
    
    @Test
    func `A removal leaves an empty marker readable by its owner only`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        
        try store.remove()
        
        #expect(try Data(contentsOf: container.marker).isEmpty)
        #expect(try container.mode(of: container.marker) == 0o600)
        #expect(try container.mode(of: container.directory) == 0o700)
        #expect(container.directoryEntries == [URLFilterPolicyLocation.withdrawalFileName])
        #expect(container.isWithdrawn)
    }
    
    @Test
    func `The next write stores the document and takes the marker away`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.remove()
        
        #expect(try store.write(Self.document))
        
        #expect(container.directoryEntries == [URLFilterPolicyLocation.fileName])
    }
    
    @Test
    func `Writing unchanged bytes takes a leftover marker away too`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        try Data().write(to: container.marker)
        
        #expect(try !store.write(Self.document))
        
        #expect(container.directoryEntries == [URLFilterPolicyLocation.fileName])
    }
    
    @Test
    func `A refused or failed write leaves the withdrawal in place`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.remove()
        
        #expect(throws: URLFilterPolicyStoreError.tooLarge) {
            try store.write(Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1))
        }
        #expect(container.isWithdrawn)
        
        // A directory where the document belongs cannot be renamed over.
        try FileManager.default.createDirectory(at: container.file, withIntermediateDirectories: false)
        #expect(throws: URLFilterPolicyStoreError.writeFailed) {
            try store.write(Self.document)
        }
        #expect(container.isWithdrawn)
    }
    
    @Test
    func `A link at the marker path is replaced, and what it pointed to is never touched`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        let victim = container.url.appending(path: "victim.txt")
        try Self.document.write(to: victim)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: victim.path(percentEncoded: false))
        try FileManager.default.createSymbolicLink(at: container.marker, withDestinationURL: victim)
        
        try store.remove()
        
        #expect(try container.type(of: container.marker) == .typeRegular)
        #expect(container.isWithdrawn)
        #expect(try Data(contentsOf: victim) == Self.document)
        #expect(try container.mode(of: victim) == 0o644)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A FIFO at the marker path neither hangs the removal nor survives it`() throws {
        let container = try Container()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        #expect(mkfifo(container.marker.path(percentEncoded: false), 0o600) == 0)
        
        try URLFilterPolicyStore(containerURL: container.url).remove()
        
        #expect(try container.type(of: container.marker) == .typeRegular)
        #expect(container.isWithdrawn)
    }
    
    @Test
    func `A directory planted at the marker path does not stop the withdrawal`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        try FileManager.default.createDirectory(at: container.marker, withIntermediateDirectories: false)
        try Data().write(to: container.marker.appending(path: "held"))
        
        #expect(try store.remove())
        
        #expect(container.directoryEntries == [URLFilterPolicyLocation.withdrawalFileName])
        #expect(container.isWithdrawn)
    }
    
    @Test(.enabled(if: getuid() != 0))
    func `A marker that cannot be written keeps the document and fails the removal`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        try store.write(Self.document)
        // A directory that is not empty and not writable: nothing in it can be unlinked.
        try FileManager.default.createDirectory(at: container.marker, withIntermediateDirectories: false)
        try Data().write(to: container.marker.appending(path: "held"))
        let path = container.marker.path(percentEncoded: false)
        #expect(chmod(path, 0o500) == 0)
        defer { _ = chmod(path, 0o700) }
        
        #expect(throws: URLFilterPolicyStoreError.removeFailed) {
            try store.remove()
        }
        
        #expect(try Data(contentsOf: container.file) == Self.document)
        #expect(!container.isWithdrawn)
    }
    
    @Test(.enabled(if: getuid() != 0))
    func `A marker that cannot be deleted does not fail the write`() throws {
        let container = try Container()
        // A directory that is not empty and not writable: nothing in it can be unlinked.
        try FileManager.default.createDirectory(at: container.marker, withIntermediateDirectories: true)
        try Data().write(to: container.marker.appending(path: "held"))
        let path = container.marker.path(percentEncoded: false)
        #expect(chmod(path, 0o500) == 0)
        defer { _ = chmod(path, 0o700) }
        
        let changed = try URLFilterPolicyStore(containerURL: container.url).write(Self.document)
        
        #expect(changed)
        #expect(try Data(contentsOf: container.file) == Self.document)
        #expect(FileManager.default.fileExists(atPath: path))
    }
    
    @Test
    func `The Safari extension reads rules, then a withdrawal, then rules again from what the store leaves`() throws {
        let container = try Container()
        let store = URLFilterPolicyStore(containerURL: container.url)
        let record = container.url.appending(path: "Private/accepted-policy.json", directoryHint: .notDirectory)
        let policy = SecurityPolicy(identifier: "store-test", revision: 4, mode: .enforce, defaultAction: .allow, rules: [])
        let document = try SchemaCodec.encode(policy)
        func reply() -> SafariRulesReply {
            SafariRulesReply(URLFilterPolicyReader.read(at: container.file), isWithdrawn: container.isWithdrawn, recordURL: record)
        }
        let compiled = try #require(SafariBlockingRules.compile(policy))
        
        try store.write(document)
        #expect(reply() == .rules(compiled, .document(isNew: true, fault: nil)))
        try store.remove()
        #expect(reply() == .withdrawn)
        try store.write(document)
        #expect(reply() == .rules(compiled, .document(isNew: false, fault: nil)))
    }
    
    // MARK: - Container
    
    @Test
    func `Without a container every write fails closed, a removal included`() {
        let store = URLFilterPolicyStore(containerURL: nil)
        
        #expect(throws: URLFilterPolicyStoreError.containerUnavailable) {
            try store.write(Self.document)
        }
        #expect(throws: URLFilterPolicyStoreError.containerUnavailable) {
            try store.remove()
        }
    }
    
    @Test
    func `The container is resolved at the first call, never when the store is built`() throws {
        let container = try Container()
        let resolutions = ResolutionCount()
        let root = container.url
        let store = URLFilterPolicyStore { resolutions.next(root) }
        
        #expect(resolutions.value == 0)
        try store.write(Self.document)
        #expect(resolutions.value == 1)
    }
    
    private final class ResolutionCount: Sendable {
        private let count = Mutex(0)
        
        var value: Int {
            count.withLock { $0 }
        }
        
        func next(_ url: URL) -> URL {
            count.withLock { $0 += 1 }
            return url
        }
    }
    
    @Test
    func `A container that is a plain file fails the write instead of writing elsewhere`() throws {
        let container = try Container()
        let blocker = container.url.appending(path: "not-a-directory")
        try Data().write(to: blocker)
        
        #expect(throws: URLFilterPolicyStoreError.writeFailed) {
            try URLFilterPolicyStore(containerURL: blocker).write(Self.document)
        }
    }
    
    @Test(arguments: [nil, "", "$(APP_GROUP_ID)"] as [String?])
    func `A host that names no usable App Group gets a store that fails closed`(identifier: String?) throws {
        var info: [String: Any] = ["CFBundleIdentifier": "com.example.host"]
        if let identifier {
            info[URLFilterPolicyStore.appGroupInfoKey] = identifier
        }
        let host = try TemporaryBundle(info: info)
        
        #expect(throws: URLFilterPolicyStoreError.containerUnavailable) {
            try URLFilterPolicyStore.appGroup(in: host.bundle).write(Self.document)
        }
    }
    
    // MARK: - Errors
    
    @Test(arguments: [
        (URLFilterPolicyStoreError.containerUnavailable, "containerUnavailable"),
        (.tooLarge, "tooLarge"),
        (.writeFailed, "writeFailed"),
        (.removeFailed, "removeFailed")
    ])
    func `A logged error is a fixed name per case`(error: URLFilterPolicyStoreError, name: String) {
        #expect(error.logName == name)
    }
    
    // MARK: - Mock
    
    @Test
    func `The mock reports a change like the real store and records every write`() throws {
        let mock = MockURLFilterPolicyStore()
        
        #expect(try mock.write(Self.document))
        #expect(try !mock.write(Self.document))
        #expect(try mock.remove())
        #expect(try !mock.remove())
        #expect(mock.writes == [Self.document, Self.document])
        #expect(mock.removeCount == 2)
        #expect(mock.stored == nil)
        #expect(mock.isWithdrawn)
        try mock.write(Self.document)
        #expect(!mock.isWithdrawn)
    }
}
