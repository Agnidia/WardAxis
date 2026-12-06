//
//  ConsoleSinkTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxisTelemetry

@Suite("Standard error console")
struct ConsoleSinkTests {
    @Test
    func `A private message is redacted even in a DEBUG build`() {
        let entry = ConsoleSink.standardErrorEntry(header: "[dns] ", message: "query example.com", privacy: .private)
        #expect(String(decoding: entry, as: UTF8.self) == "[dns] \(Log.Privacy.redactedPlaceholder)\n")
    }
    
    @Test
    func `A public message passes unchanged`() {
        let entry = ConsoleSink.standardErrorEntry(header: "[dns] ", message: "Proxy started", privacy: .public)
        #expect(String(decoding: entry, as: UTF8.self) == "[dns] Proxy started\n")
    }
    
    @Test
    func `An oversize entry is cut to the log file bound`() {
        let message = String(repeating: "a", count: LogFileLimits.maximumEntryBytes * 4)
        let entry = ConsoleSink.standardErrorEntry(header: "", message: message, privacy: .public)
        #expect(entry.count <= LogFileLimits.maximumEntryBytes)
        #expect(String(decoding: entry, as: UTF8.self).hasSuffix(LogFileLimits.truncationMarker))
    }

#if !canImport(Darwin)
    @Test
    func `The log file gets a private message redacted even in a DEBUG build`() {
        #expect(Log.fileMessage("query example.com", privacy: .private) == Log.Privacy.redactedPlaceholder)
    }
#endif
}
