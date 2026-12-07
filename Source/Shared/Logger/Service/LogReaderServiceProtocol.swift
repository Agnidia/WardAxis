//
//  LogReaderServiceProtocol.swift
//
//  Created on 04.05.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Reads the persisted log file that `FileLogHandler` writes, and exposes parsed `LogEntry` arrays
/// and an export helper. The protocol is `Sendable`, not `@MainActor`: conformers run disk I/O off
/// the main actor.
protocol LogReaderServiceProtocol: Sendable {
    /// Returns recent entries in file order, within the byte, entry-size and count limits.
    /// A cut first line and oversize entries are omitted.
    func loadEntries() async throws -> [LogEntry]
    
    /// Writes `entries` as one line per entry to `FileManager.default.temporaryDirectory`, named
    /// `wardaxis-logs-YYYYMMDD-HHmmss.txt` (device-local time).
    ///
    /// - Returns: URL of the temp file, suitable for `ShareLink`.
    /// - Throws: `LogReaderError.writeFailed` on I/O failure.
    func exportEntries(_ entries: [LogEntry]) async throws -> URL
    
    /// Discards pending entries and truncates the live file; deletion failures throw.
    func clearEntries() async throws
}
