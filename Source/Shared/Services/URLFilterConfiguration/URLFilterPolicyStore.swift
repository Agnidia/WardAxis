//
//  URLFilterPolicyStore.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy
import WardAxisTelemetry

/// Why the policy document could not be stored. Fixed names only, never a path or a document byte.
enum URLFilterPolicyStoreError: Error, Equatable, Sendable {
    /// The App Group container is not reachable, so the extension could not read a document either.
    case containerUnavailable
    /// The document is larger than ``SchemaLimits/maximumDocumentSize``; the extension would refuse it.
    case tooLarge
    case writeFailed
    case removeFailed
    
    var logName: String {
        switch self {
        case .containerUnavailable: "containerUnavailable"
        case .tooLarge: "tooLarge"
        case .writeFailed: "writeFailed"
        case .removeFailed: "removeFailed"
        }
    }
}

/// Hands the policy document to the URLFilter extension. The system URL filter has no provider
/// configuration, so the App Group container is the only channel (ADR 0038 D3).
protocol URLFilterPolicyStoreProtocol: Sendable {
    /// Stores `document` for the extensions, then deletes the withdrawal marker. Returns `true` when the
    /// stored bytes changed, so the caller resets the PIR cache only then. A marker that cannot be deleted
    /// does not fail the write, because the document wins over it.
    @discardableResult
    func write(_ document: Data) throws(URLFilterPolicyStoreError) -> Bool
    
    /// Withdraws the stored document (ADR 0043 D3): puts the withdrawal marker in place, then deletes the
    /// document. Only a removal does this. The URL filter keeps the policy it accepted when the file is
    /// gone, and the Safari extension clears its rules on the marker. A marker that cannot be written fails
    /// the call before the document is touched. `true` when a document file went.
    @discardableResult
    func remove() throws(URLFilterPolicyStoreError) -> Bool
}

/// Writes `URLFilter/policy.json` and the withdrawal marker in the App Group container.
///
/// Trust boundary: TB2. The extension reads the file and refuses anything it does not accept, so this
/// writer is the one place that decides who can change it: the directory is `0700` and the file `0600`,
/// and a write is a temporary file of its own that replaces the old one in one step, so the extension
/// never reads half a document. A document above the schema limit is refused here, before it reaches
/// the disk. The location names come from `WardAxisPolicy`, which the extension reads too. The file
/// itself is not trusted: another member of the group may have replaced it with a link or a FIFO, so
/// it is read through `BoundedFileReader` and replaced by a rename, which never follows a link.
struct URLFilterPolicyStore: URLFilterPolicyStoreProtocol {
    /// Info.plist key the build fills from `APP_GROUP_ID`.
    static let appGroupInfoKey = URLFilterPolicyLocation.appGroupInfoKey
    
    private static let logger = Log(category: .filter)
    
    private let resolveContainer: @Sendable () -> URL?
    
    /// `containerURL` is the App Group container; `nil` makes every call fail with
    /// ``URLFilterPolicyStoreError/containerUnavailable``.
    init(containerURL: URL?) {
        resolveContainer = { containerURL }
    }
    
    /// `resolveContainer` runs at each call, never at construction.
    init(resolveContainer: @escaping @Sendable () -> URL?) {
        self.resolveContainer = resolveContainer
    }
    
    /// The store in the App Group that `bundle` names in Info.plist. The container is resolved at the
    /// first write, not here: building the app container reaches no group directory. A missing or
    /// unreachable group fails closed.
    static func appGroup(in bundle: Bundle) -> URLFilterPolicyStore {
        guard URLFilterPolicyLocation.appGroupIdentifier(in: bundle) != nil else {
            return URLFilterPolicyStore(containerURL: nil)
        }
        return URLFilterPolicyStore {
            URLFilterPolicyLocation.appGroupContainer(in: bundle)
        }
    }
    
    @discardableResult
    func write(_ document: Data) throws(URLFilterPolicyStoreError) -> Bool {
        let containerURL = try container()
        let fileURL = URLFilterPolicyLocation.fileURL(inContainer: containerURL)
        guard document.count <= SchemaLimits.maximumDocumentSize else {
            throw .tooLarge
        }
        let changed: Bool
        do {
            try PrivateFileWriter.prepareDirectory(fileURL.deletingLastPathComponent())
            changed = Self.currentBytes(at: fileURL) != document
            if changed {
                try PrivateFileWriter.replace(fileURL, with: document)
            } else {
                // The bytes stay; the mode is made sure again in case an earlier write left another.
                try FileManager.default.setAttributes([.posixPermissions: PrivateFileMode.file], ofItemAtPath: fileURL.path(percentEncoded: false))
            }
        } catch {
            throw .writeFailed
        }
        // Only after the document is in place, so no step leaves the marker with no document.
        removeWithdrawalMarker(at: URLFilterPolicyLocation.withdrawalURL(inContainer: containerURL))
        return changed
    }
    
    @discardableResult
    func remove() throws(URLFilterPolicyStoreError) -> Bool {
        let containerURL = try container()
        let fileURL = URLFilterPolicyLocation.fileURL(inContainer: containerURL)
        let markerURL = URLFilterPolicyLocation.withdrawalURL(inContainer: containerURL)
        do {
            try PrivateFileWriter.prepareDirectory(markerURL.deletingLastPathComponent())
            // A directory planted at the path would stop the rename. The document is still in force here.
            try PrivateFileWriter.removeIfPresent(markerURL)
            try PrivateFileWriter.replace(markerURL, with: Data())
        } catch {
            throw .removeFailed
        }
        do {
            return try PrivateFileWriter.removeIfPresent(fileURL)
        } catch {
            throw .removeFailed
        }
    }
    
    // MARK: - Private
    
    private func container() throws(URLFilterPolicyStoreError) -> URL {
        guard let containerURL = resolveContainer() else {
            throw .containerUnavailable
        }
        return containerURL
    }
    
    private func removeWithdrawalMarker(at markerURL: URL) {
        do {
            try PrivateFileWriter.removeIfPresent(markerURL)
        } catch {
            Self.logger.warning("URL filter withdrawal marker not removed: \(Log.safeName(of: error))", privacy: .public)
        }
    }
    
    /// The stored bytes, or `nil` when there is no file, it is not a regular file, it is unreadable, or it
    /// is above the limit (such a file differs from any document this writer accepts). Read from one
    /// descriptor opened without following a link and without blocking, so a link or a FIFO placed at the
    /// path can neither redirect nor hang the main actor.
    private static func currentBytes(at fileURL: URL) -> Data? {
        if case .data(let data) = BoundedFileReader.read(at: fileURL, maximum: SchemaLimits.maximumDocumentSize) {
            return data
        }
        return nil
    }
}
