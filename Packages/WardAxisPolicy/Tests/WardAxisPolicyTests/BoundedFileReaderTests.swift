//
//  BoundedFileReaderTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxisPolicy

/// TB2: the path sits where another process can swap it for a link, a FIFO or a growing file.
@Suite("Bounded file reader")
struct BoundedFileReaderTests {
    @Test
    func `A regular file is read whole`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(Data("hello".utf8), as: "a")
        
        #expect(BoundedFileReader.read(at: file, maximum: 16) == .data(Data("hello".utf8)))
    }
    
    @Test
    func `A file of exactly the bound is read, and an empty one gives empty data`() throws {
        let workspace = try Workspace()
        
        #expect(try BoundedFileReader.read(at: workspace.write(Data(repeating: 1, count: 16), as: "a"), maximum: 16) == .data(Data(repeating: 1, count: 16)))
        #expect(try BoundedFileReader.read(at: workspace.write(Data(), as: "b"), maximum: 16) == .data(Data()))
    }
    
    @Test
    func `A file one byte over the bound is too large, by its size`() throws {
        let workspace = try Workspace()
        
        #expect(try BoundedFileReader.read(at: workspace.write(Data(repeating: 1, count: 17), as: "a"), maximum: 16) == .tooLarge)
    }
    
    @Test
    func `A file that grew after the size check is too large by the bytes read, and is never read whole`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(Data(repeating: 1, count: 4), as: "a")
        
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
        let workspace = try Workspace()
        
        #expect(BoundedFileReader.read(at: workspace.directory.appendingPathComponent("none"), maximum: 16) == .absent)
    }
    
    @Test
    func `A directory, a link and a dangling link are unreadable`() throws {
        let workspace = try Workspace()
        let target = try workspace.write(Data("x".utf8), as: "target")
        let link = workspace.directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let dangling = workspace.directory.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: workspace.directory.appendingPathComponent("none"))
        
        #expect(BoundedFileReader.read(at: workspace.directory, maximum: 16) == .unreadable)
        #expect(BoundedFileReader.read(at: link, maximum: 16) == .unreadable)
        #expect(BoundedFileReader.read(at: dangling, maximum: 16) == .unreadable)
    }
    
    @Test
    func `A path below a file is unreadable, not absent`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(Data("x".utf8), as: "a")
        
        #expect(BoundedFileReader.read(at: file.appendingPathComponent("b"), maximum: 16) == .unreadable)
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test
    func `A FIFO is unreadable and the read does not wait for a writer`() throws {
        let workspace = try Workspace()
        let fifo = workspace.directory.appendingPathComponent("fifo")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        
        #expect(BoundedFileReader.read(at: fifo, maximum: 16) == .unreadable)
    }
#endif

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test(.enabled(if: getuid() != 0))
    func `A file the system refuses to open is transient, not unreadable`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(Data("x".utf8), as: "a")
        #expect(chmod(file.path, 0) == 0)
        defer { _ = chmod(file.path, 0o600) }
        
        #expect(BoundedFileReader.read(at: file, maximum: 16) == .transient)
    }
#endif

    @Test
    func `A negative bound reads nothing`() throws {
        let workspace = try Workspace()
        
        #expect(try BoundedFileReader.read(at: workspace.write(Data("x".utf8), as: "a"), maximum: -1) == .unreadable)
    }
}
