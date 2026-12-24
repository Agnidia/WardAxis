//
//  PrivateFileWriterTests.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

struct PrivateFileWriterTests {
    @Test
    func `A replaced file and its directory are readable by the owner only`() throws {
        let temporary = try TemporaryDirectory(prefix: "private-file-writer")
        let directory = temporary.url.appendingPathComponent("Private", isDirectory: true)
        let file = directory.appendingPathComponent("file.json", isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        
        try PrivateFileWriter.prepareDirectory(directory)
        try PrivateFileWriter.replace(file, with: Data("old".utf8))
        try PrivateFileWriter.replace(file, with: Data("new".utf8))
        
        #expect(try Data(contentsOf: file) == Data("new".utf8))
        #expect(try posixPermissions(of: file) == PrivateFileMode.file)
        #expect(try posixPermissions(of: directory) == PrivateFileMode.directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) == ["file.json"])
    }
    
    @Test
    func `A link at the path is replaced or removed, and its target is never touched`() throws {
        let temporary = try TemporaryDirectory(prefix: "private-file-writer")
        let victim = temporary.url.appendingPathComponent("victim", isDirectory: false)
        let link = temporary.url.appendingPathComponent("link", isDirectory: false)
        try Data("victim".utf8).write(to: victim)
        
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: victim)
        #expect(try PrivateFileWriter.removeIfPresent(link))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: victim)
        try PrivateFileWriter.replace(link, with: Data("new".utf8))
        
        #expect(try Data(contentsOf: link) == Data("new".utf8))
        #expect(try Data(contentsOf: victim) == Data("victim".utf8))
    }
    
    @Test
    func `A replacement that fails leaves no temporary file`() throws {
        let temporary = try TemporaryDirectory(prefix: "private-file-writer")
        let target = temporary.url.appendingPathComponent("taken", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        
        #expect(throws: (any Error).self) {
            try PrivateFileWriter.replace(target, with: Data())
        }
        
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.url.path(percentEncoded: false)) == ["taken"])
    }
    
    @Test
    func `Removing nothing is no error`() throws {
        let temporary = try TemporaryDirectory(prefix: "private-file-writer")
        
        #expect(try !PrivateFileWriter.removeIfPresent(temporary.url.appendingPathComponent("absent", isDirectory: false)))
    }
    
    @Test
    func `A linked directory is refused, and its target keeps its mode and content`() throws {
        let temporary = try TemporaryDirectory(prefix: "private-file-writer")
        let target = temporary.url.appendingPathComponent("target", isDirectory: true)
        let link = temporary.url.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        try FileManager.default.createSymbolicLink(
            atPath: temporary.url.appendingPathComponent("link", isDirectory: false).path(percentEncoded: false),
            withDestinationPath: target.path(percentEncoded: false)
        )
        
        #expect(throws: (any Error).self) {
            try PrivateFileWriter.prepareDirectory(link)
        }
        
        #expect(try posixPermissions(of: target) == 0o755)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path(percentEncoded: false)).isEmpty)
    }
}
