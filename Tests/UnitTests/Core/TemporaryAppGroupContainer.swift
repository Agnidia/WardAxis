//
//  TemporaryAppGroupContainer.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisPolicy

/// An App Group container on disk, with the paths the app and its extensions share. Deleted when the
/// value goes away.
final class TemporaryAppGroupContainer {
    let url: URL

    var directory: URL {
        url.appending(path: URLFilterPolicyLocation.directoryName, directoryHint: .isDirectory)
    }

    var file: URL {
        URLFilterPolicyLocation.fileURL(inContainer: url)
    }

    var marker: URL {
        URLFilterPolicyLocation.withdrawalURL(inContainer: url)
    }

    var statusFile: URL {
        URLFilterPolicyLocation.safariStatusURL(inContainer: url)
    }

    /// What the Safari extension makes of the marker.
    var isWithdrawn: Bool {
        URLFilterPolicyLocation.isWithdrawn(at: marker)
    }

    var directoryEntries: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
    }

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "WardAxisAppGroupTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func type(of url: URL) throws -> FileAttributeType? {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.type] as? FileAttributeType
    }

    func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return try #require(attributes[.posixPermissions] as? Int)
    }
}
