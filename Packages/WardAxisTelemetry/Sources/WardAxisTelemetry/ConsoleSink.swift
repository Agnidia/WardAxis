//
//  ConsoleSink.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
#if canImport(os)
import os
#else
import Synchronization
#endif

/// The process console: the unified log on Apple platforms, standard error elsewhere (ADR 0034).
struct ConsoleSink: Sendable {
#if canImport(os)
    let logger: os.Logger
    
    init(subsystem: String, category: String) {
        logger = os.Logger(subsystem: subsystem, category: category)
    }
    
    func write(header: String, message: String, level: Log.Level, privacy: Log.Privacy) {
        // os.Logger takes privacy only as a literal argument, hence one call per case.
        switch privacy {
        case .public:
            logger.log(level: level.osLogType, "\(header, privacy: .public)\(message, privacy: .public)")
        case .private:
            logger.log(level: level.osLogType, "\(header, privacy: .public)\(message, privacy: .private)")
        }
    }
#else
    /// One writer at a time: a pipe keeps only writes up to PIPE_BUF whole, and an entry may be longer.
    private static let standardError = Mutex(FileHandle.standardError)
    
    init(subsystem _: String, category _: String) {}
    
    func write(header: String, message: String, level _: Log.Level, privacy: Log.Privacy) {
        // A closed standard error must not end the process.
        let entry = Self.standardErrorEntry(header: header, message: message, privacy: privacy)
        Self.standardError.withLock { handle in
            try? handle.write(contentsOf: entry)
        }
    }
#endif

    /// Standard error has no private-data gate and a service manager stores it, so a private
    /// message is redacted in every build: `swift build` defaults to DEBUG.
    static func standardErrorEntry(header: String, message: String, privacy: Log.Privacy) -> Data {
        let text = privacy == .public ? message : Log.Privacy.redactedPlaceholder
        return FileLogHandler.boundedEntry(header + text)
    }
}
