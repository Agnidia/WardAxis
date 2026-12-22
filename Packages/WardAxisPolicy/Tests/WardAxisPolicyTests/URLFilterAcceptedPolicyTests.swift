//
//  URLFilterAcceptedPolicyTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private extension TemporaryDirectory {
    var record: URL {
        url.appendingPathComponent("Private", isDirectory: true).appendingPathComponent("accepted.json")
    }
}

private func makePolicy(revision: Int64, hosts: [String]) -> SecurityPolicy {
    SecurityPolicy(
        identifier: "accepted-test",
        revision: revision,
        mode: .enforce,
        defaultAction: .allow,
        rules: [.fixture(.deny, match: PolicyMatch(destinationHosts: hosts))]
    )
}

private func makeRecord(revision: Int64 = 7, hosts: [String] = ["ads.example", "*.tracker.example"]) throws -> URLFilterAcceptedPolicy {
    let policy = makePolicy(revision: revision, hosts: hosts)
    let prefilter = try #require(URLFilterPrefilter(keywords: URLFilterKeywords.compile(policy).keywords))
    return try #require(URLFilterAcceptedPolicy(policy: policy, prefilter: prefilter))
}

/// The record that makes a replay or a downgrade visible, and that keeps the accepted policy when a
/// group member's document is refused, lives outside the App Group. A damaged record must never read
/// as a fresh start, and a system fault must never read as a damaged record.
@Suite("URL filter accepted policy record")
struct URLFilterAcceptedPolicyTests {
    private func writeRaw(_ text: String, in directory: TemporaryDirectory) throws {
        try FileManager.default.createDirectory(at: directory.record.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: directory.record)
    }
    
    private func usable(_ record: URLFilterAcceptedPolicy) throws -> URLFilterAcceptedPolicy.Loaded {
        let policy = try #require(try? SchemaCodec.decode(SecurityPolicy.self, from: record.document))
        let prefilter = try #require(URLFilterPrefilter(keywords: URLFilterKeywords.compile(policy).keywords))
        return .accepted(record, rebuilt: prefilter)
    }
    
    @Test
    func `No file means no policy was ever accepted`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        
        #expect(URLFilterAcceptedPolicy.load(from: directory.record) == .none)
    }
    
    @Test
    func `A saved record loads back with its document, in a private directory and a private file`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        let value = try makeRecord()
        
        #expect(value.save(to: directory.record))
        
        #expect(try URLFilterAcceptedPolicy.load(from: directory.record) == usable(value))
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let fileMode = try FileManager.default.attributesOfItem(atPath: directory.record.path)[.posixPermissions] as? Int
        let directoryMode = try FileManager.default.attributesOfItem(atPath: directory.record.deletingLastPathComponent().path)[.posixPermissions] as? Int
        #expect(fileMode == 0o600)
        #expect(directoryMode == 0o700)
#endif
    }
    
    @Test
    func `The record holds the document the policy encodes to`() throws {
        let policy = makePolicy(revision: 7, hosts: ["ads.example"])
        let value = try makeRecord(hosts: ["ads.example"])
        
        #expect(try value.document == SchemaCodec.encode(policy))
        #expect(value.revision == 7)
    }
    
    @Test
    func `The rebuilt prefilter is byte equal to the one built when the policy was accepted`() throws {
        let policy = makePolicy(revision: 7, hosts: ["ads.example", "*.tracker.example"])
        let built = try #require(URLFilterPrefilter(keywords: URLFilterKeywords.compile(policy).keywords))
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        #expect(try makeRecord().save(to: directory.record))
        
        guard case .accepted(let loaded, let rebuilt) = URLFilterAcceptedPolicy.load(from: directory.record) else {
            Issue.record("the record did not load")
            return
        }
        
        #expect(rebuilt == built)
        #expect(rebuilt.bits == built.bits)
        #expect(loaded.tag == built.tag)
    }
    
    @Test
    func `A save replaces the record and leaves no temporary file`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        #expect(try makeRecord().save(to: directory.record))
        let newer = try makeRecord(revision: 8, hosts: ["other.example"])
        
        #expect(newer.save(to: directory.record))
        
        #expect(try URLFilterAcceptedPolicy.load(from: directory.record) == usable(newer))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.record.deletingLastPathComponent().path) == ["accepted.json"])
    }
    
    @Test
    func `A save removes the temporary files an earlier crash left, and nothing else`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        let folder = directory.record.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("accepted.json.\(UUID().uuidString).tmp"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("accepted.json.\(UUID().uuidString).tmp"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("other.json.keep.tmp"))
        let value = try makeRecord()
        
        #expect(value.save(to: directory.record))
        
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["accepted.json", "other.json.keep.tmp"])
    }
    
    @Test
    func `A save that cannot create its directory fails and keeps the old record`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        let value = try makeRecord()
        #expect(value.save(to: directory.record))
        // The parent of the record's directory is now a file.
        let blocker = directory.url.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        
        #expect(!value.save(to: blocker.appendingPathComponent("sub").appendingPathComponent("accepted.json")))
        #expect(try URLFilterAcceptedPolicy.load(from: directory.record) == usable(value))
    }
    
    @Test(arguments: [
        "", "not json", "{}", "[]",
        #"{"revision":0,"tag":"v1-x","document":""}"#,
        #"{"revision":-1,"tag":"v1-x","document":""}"#,
        #"{"revision":0,"tag":"v1-x"}"#,
        #"{"revision":1,"tag":"","document":""}"#,
        #"{"revision":1,"tag":""}"#,
        #"{"revision":"1","tag":"v1-x","document":""}"#,
        #"{"revision":1}"#,
        #"{"tag":"v1-x"}"#,
        #"{"revision":1,"tag":"v1-x","document":"not base64!"}"#,
        #"{"revision":1,"tag":"v1-x","document":42}"#
    ])
    func `A record that is not well formed is unreadable, never a fresh start`(_ text: String) throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        try writeRaw(text, in: directory)
        
        #expect(URLFilterAcceptedPolicy.load(from: directory.record) == .unreadable)
    }
    
    @Test(arguments: [
        #"{"revision":7,"tag":"v1-0123456789abcdef-100"}"#,
        #"{"tag":"v1-09f30f07b668742e-15","revision":4}"#,
        #"{"revision":7,"tag":"v1-0123456789abcdef-100","document":""}"#,
        #"{"revision":7,"tag":"v1-0123456789abcdef-100","document":"e30="}"#
    ])
    func `A well formed record without a document that validates is a floor for its revision`(_ text: String) throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        try writeRaw(text, in: directory)
        
        let loaded = URLFilterAcceptedPolicy.load(from: directory.record)
        
        guard case .floor(let revision, let tag) = loaded else {
            Issue.record("the record was not a floor")
            return
        }
        #expect(revision == (text.contains(#""revision":4"#) ? 4 : 7))
        #expect(!tag.isEmpty)
    }
    
    @Test
    func `The record the test iPhone holds is a floor of revision 4`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        try writeRaw(#"{"tag":"v1-09f30f07b668742e-15","revision":4}"#, in: directory)
        
        #expect(URLFilterAcceptedPolicy.load(from: directory.record) == .floor(revision: 4, tag: "v1-09f30f07b668742e-15"))
    }
    
    @Test
    func `A record over the bound or with a tag over the bound is unreadable`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        let value = try makeRecord()
        let longTag = String(repeating: "a", count: URLFilterAcceptedPolicy.maximumTagLength + 1)
        try writeRaw(#"{"revision":7,"tag":"\#(longTag)","document":"\#(value.document.base64EncodedString())"}"#, in: directory)
        #expect(URLFilterAcceptedPolicy.load(from: directory.record) == .unreadable)
        
        try Data(repeating: UInt8(ascii: " "), count: URLFilterAcceptedPolicy.maximumFileSize + 1).write(to: directory.record)
        #expect(URLFilterAcceptedPolicy.load(from: directory.record) == .unreadable)
    }
    
    @Test
    func `A stored document that is not a policy of the revision the record names leaves a floor`() throws {
        let genuine = try makeRecord()
        let otherRevision = try makeRecord(revision: 8).document
        let overBound = Data(repeating: UInt8(ascii: " "), count: SchemaLimits.maximumDocumentSize + 1)
        
        for document in [Data(), Data("{}".utf8), Data("not json".utf8), otherRevision, overBound] {
            let value = URLFilterAcceptedPolicy(revision: genuine.revision, tag: genuine.tag, document: document)
            let directory = try TemporaryDirectory(prefix: "accepted-policy")
            
            #expect(value.rebuilt() == nil)
            #expect(value.save(to: directory.record))
            #expect(URLFilterAcceptedPolicy.load(from: directory.record) == .floor(revision: genuine.revision, tag: genuine.tag))
        }
    }
    
    @Test
    func `A document that validates gives the tag the current build compiles, not the one stored`() throws {
        let genuine = try makeRecord()
        let stale = URLFilterAcceptedPolicy(revision: genuine.revision, tag: "v1-0000000000000000-1", document: genuine.document)
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        #expect(stale.save(to: directory.record))
        
        guard case .accepted(let loaded, let rebuilt) = URLFilterAcceptedPolicy.load(from: directory.record) else {
            Issue.record("the record did not load")
            return
        }
        
        #expect(loaded.tag == genuine.tag)
        #expect(rebuilt.tag == genuine.tag)
        #expect(loaded.revision == genuine.revision)
    }
    
    private func nearTheBound(hostPrefix: String) throws -> SecurityPolicy {
        var rules: [PolicyRule] = []
        var index = 0
        var policy = makePolicy(revision: 3, hosts: ["seed.example"])
        func rebuild(_ rules: [PolicyRule]) -> SecurityPolicy {
            SecurityPolicy(identifier: "large", revision: 3, mode: .enforce, defaultAction: .allow, rules: rules)
        }
        var size = 0
        while size < SchemaLimits.maximumDocumentSize - 2048 {
            let hosts = (0..<PolicyLimits.maximumHostsPerRule).map { "\(hostPrefix)\(index)-\($0).example" }
            rules.append(.fixture(.deny, match: PolicyMatch(destinationHosts: hosts), identifier: "r\(index)"))
            policy = rebuild(rules)
            size = try SchemaCodec.encode(policy).count
            index += 1
        }
        var single = 0
        while true {
            let candidate = rebuild(rules + [.fixture(.deny, match: PolicyMatch(destinationHosts: ["\(hostPrefix)x\(single).example"]), identifier: "s\(single)")])
            guard let encoded = try? SchemaCodec.encode(candidate), encoded.count <= SchemaLimits.maximumDocumentSize else {
                break
            }
            rules = rules + [.fixture(.deny, match: PolicyMatch(destinationHosts: ["\(hostPrefix)x\(single).example"]), identifier: "s\(single)")]
            policy = candidate
            single += 1
            if encoded.count >= SchemaLimits.maximumDocumentSize - 64 {
                break
            }
        }
        return policy
    }
    
    @Test(arguments: ["o", "oooooooooooooooooooooooooooo", "z", "x-o-"])
    func `A record of a document at the bound is stored and read back`(_ hostPrefix: String) throws {
        let policy = try nearTheBound(hostPrefix: hostPrefix)
        let document = try SchemaCodec.encode(policy)
        let prefilter = try #require(URLFilterPrefilter(keywords: URLFilterKeywords.compile(policy).keywords))
        let value = try #require(URLFilterAcceptedPolicy(policy: policy, prefilter: prefilter))
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        
        #expect(document.count >= SchemaLimits.maximumDocumentSize - 64 - 64)
        #expect(value.save(to: directory.record))
        
        #expect(URLFilterAcceptedPolicy.load(from: directory.record) == .accepted(value, rebuilt: prefilter))
    }
    
    @Test
    func `A slash in the Base64 is not escaped, so the file stays within its bound`() throws {
        // 0x3f at every third byte gives a slash in every group of four.
        let document = Data(repeating: 0x3F, count: SchemaLimits.maximumDocumentSize)
        let value = URLFilterAcceptedPolicy(revision: 1, tag: "v1-x", document: document)
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        
        #expect(value.save(to: directory.record))
        
        let bytes = try Data(contentsOf: directory.record)
        #expect(bytes.count <= URLFilterAcceptedPolicy.maximumFileSize)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("\\/"))
    }
    
    @Test
    func `A record that would be over the bound is not saved, and the old record stays`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        let value = try makeRecord()
        #expect(value.save(to: directory.record))
        let tooBig = URLFilterAcceptedPolicy(revision: 9, tag: "v1-x", document: Data(repeating: 0x3F, count: SchemaLimits.maximumDocumentSize * 2))
        
        #expect(!tooBig.save(to: directory.record))
        
        #expect(try URLFilterAcceptedPolicy.load(from: directory.record) == usable(value))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.record.deletingLastPathComponent().path) == ["accepted.json"])
    }
    
    @Test
    func `The record bound holds the Base64 of the largest document`() {
        let largest = Data(repeating: 0, count: SchemaLimits.maximumDocumentSize).base64EncodedString().utf8.count
        
        #expect(URLFilterAcceptedPolicy.maximumFileSize > largest)
        #expect(URLFilterAcceptedPolicy.maximumFileSize <= largest + 2048)
    }
    
    @Test
    func `A policy the writer's validation refuses cannot become a record`() throws {
        let invalid = SecurityPolicy(identifier: "", revision: 1, mode: .enforce, defaultAction: .allow, rules: [])
        let prefilter = try #require(URLFilterPrefilter(keywords: []))
        
        #expect(URLFilterAcceptedPolicy(policy: invalid, prefilter: prefilter) == nil)
    }
    
    @Test
    func `A symbolic link in place of the record is unreadable`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        #expect(try makeRecord().save(to: directory.record))
        let link = directory.url.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory.record)
        
        #expect(URLFilterAcceptedPolicy.load(from: link) == .unreadable)
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test(.enabled(if: getuid() != 0))
    func `A record the system cannot read now is unavailable, never damaged and never absent`() throws {
        let directory = try TemporaryDirectory(prefix: "accepted-policy")
        #expect(try makeRecord().save(to: directory.record))
        #expect(chmod(directory.record.path, 0) == 0)
        defer { _ = chmod(directory.record.path, 0o600) }
        
        #expect(URLFilterAcceptedPolicy.load(from: directory.record) == .unavailable)
    }
#endif
}
