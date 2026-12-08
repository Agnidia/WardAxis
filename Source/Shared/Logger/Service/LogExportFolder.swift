//
//  LogExportFolder.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The temporary folder that holds the one log export a share sheet may still read.
///
/// An export copies the log, which holds private messages in DEBUG builds, into plain
/// text, so a new export or a log deletion removes every earlier one.
enum LogExportFolder {
    static var standard: URL {
        FileManager.default.temporaryDirectory.appending(path: "LogExports", directoryHint: .isDirectory)
    }
    
    /// Writes `body` as the folder's only file.
    static func replace(in folder: URL, with body: String, named filename: String) throws -> URL {
        removeAll(in: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: filename)
        try body.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    
    static func removeAll(in folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }
}
