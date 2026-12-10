//
//  BoundedFileReaderTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxisPolicy

/// A private directory per test, removed with the value.
private final class Directory: Sendable {
    let url: URL
    
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("bounded-reader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    
    deinit {
        try? FileManager.default.removeItem(at: url)
    }
    
    func file(_ name: String, _ data: Data) throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }
}

/// TB2: the path sits where another process can swap it for a link, a FIFO or a growing file.
@Suite("Bounded file reader")
struct BoundedFileReaderTests {
    @Test
    func `A regular file is read whole`() throws {
        let directory = try Directory()
        let file = try directory.file("a", Data("hello".utf8))
        
        #expect(BoundedFileReader.read(at: file, maximum: 16) == .data(Data("hello".utf8)))
    }
    
    @Test
    func `A file of exactly the bound is read, and an empty one gives empty data`() throws {
        let directory = try Directory()
        
        #expect(try BoundedFileReader.read(at: directory.file("a", Data(repeating: 1, count: 16)), maximum: 16) == .data(Data(repeating: 1, count: 16)))
        #expect(try BoundedFileReader.read(at: directory.file("b", Data()), maximum: 16) == .data(Data()))
    }
    
    @Test
    func `A file one byte over the bound is too large, by its size`() throws {
        let directory = try Directory()
        
        #expect(try BoundedFileReader.read(at: directory.file("a", Data(repeating: 1, count: 17)), maximum: 16) == .tooLarge)
    }
    
    @Test
    func `A file that grew after the size check is too large by the bytes read, and is never read whole`() throws {
        let directory = try Directory()
        let file = try directory.file("a", Data(repeating: 1, count: 4))
        
        let result = BoundedFileReader.read(at: file, maximum: 16, afterStat: {
            let handle = try? FileHandle(forWritingTo: file)
            _ = try? handle?.seekToEnd()
            try? handle?.write(contentsOf: Data(repeating: 2, count: 1_000_000))
            try? handle?.close()
        })
        
        #expect(result == .tooLarge)
    }
    
    @Test
    func `A missing file is absent`() throws {
        let directory = try Directory()
        
        #expect(BoundedFileReader.read(at: directory.url.appendingPathComponent("none"), maximum: 16) == .absent)
    }
    
    @Test
    func `A directory, a link and a dangling link are unreadable`() throws {
        let directory = try Directory()
        let target = try directory.file("target", Data("x".utf8))
        let link = directory.url.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let dangling = directory.url.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: directory.url.appendingPathComponent("none"))
        
        #expect(BoundedFileReader.read(at: directory.url, maximum: 16) == .unreadable)
        #expect(BoundedFileReader.read(at: link, maximum: 16) == .unreadable)
        #expect(BoundedFileReader.read(at: dangling, maximum: 16) == .unreadable)
    }
    
    @Test
    func `A path below a file is unreadable, not absent`() throws {
        let directory = try Directory()
        let file = try directory.file("a", Data("x".utf8))
        
        #expect(BoundedFileReader.read(at: file.appendingPathComponent("b"), maximum: 16) == .unreadable)
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test
    func `A FIFO is unreadable and the read does not wait for a writer`() throws {
        let directory = try Directory()
        let fifo = directory.url.appendingPathComponent("fifo")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        
        #expect(BoundedFileReader.read(at: fifo, maximum: 16) == .unreadable)
    }
#endif

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test(.enabled(if: getuid() != 0))
    func `A file the system refuses to open is transient, not unreadable`() throws {
        let directory = try Directory()
        let file = try directory.file("a", Data("x".utf8))
        #expect(chmod(file.path, 0) == 0)
        defer { _ = chmod(file.path, 0o600) }
        
        #expect(BoundedFileReader.read(at: file, maximum: 16) == .transient)
    }
#endif

    @Test
    func `A negative bound reads nothing`() throws {
        let directory = try Directory()
        
        #expect(try BoundedFileReader.read(at: directory.file("a", Data("x".utf8)), maximum: -1) == .unreadable)
    }
}
