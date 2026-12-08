//
//  TemporaryBundle.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// A bundle on disk whose Info.plist holds exactly `info`, so a test can model a host that
/// names one extension and not the other. Deleted when the value goes away.
final class TemporaryBundle {
    let bundle: Bundle
    private let directory: URL
    
    init(info: [String: Any]) throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "WardAxisTests-\(UUID().uuidString).bundle")
        let contents = directory.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        guard let bundle = Bundle(url: directory) else {
            throw CocoaError(.fileReadUnknown)
        }
        self.bundle = bundle
    }
    
    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The unit-test bundle, whose Info.plist names no extension, for tests of a host that is
/// missing its extension identifiers.
enum TestBundle {
    private final class Token {}
    
    static var unitTests: Bundle {
        Bundle(for: Token.self)
    }
}
