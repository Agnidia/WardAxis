//
//  TemporaryDirectory.swift
//
//  Created on 18.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// A fresh directory for one test, removed when the value goes away, so file tests never share or
/// leave state.
public final class TemporaryDirectory: Sendable {
    public let url: URL
    
    /// `prefix` names the directory, so a leftover one shows which suite made it.
    public init(prefix: String) throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    
    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
