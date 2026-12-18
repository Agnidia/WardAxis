//
//  URLFilterPolicyStore.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy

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
    /// Stores `document` for the extension. Returns `true` when the stored bytes changed, so the caller
    /// resets the PIR cache only then.
    @discardableResult
    func write(_ document: Data) throws(URLFilterPolicyStoreError) -> Bool
    
    /// Deletes the stored document, which only a removed configuration does: the extension keeps the
    /// policy it accepted when the file is gone, so a deletion never lifts a block. `true` when a file went.
    @discardableResult
    func remove() throws(URLFilterPolicyStoreError) -> Bool
}

/// Writes `URLFilter/policy.json` in the App Group container.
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
    
    private static let directoryMode = PrivateFileMode.directory
    private static let fileMode = PrivateFileMode.file
    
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
        guard let identifier = bundle.object(forInfoDictionaryKey: appGroupInfoKey) as? String,
              !identifier.isEmpty, !identifier.isUnexpandedBuildSetting
        else {
            return URLFilterPolicyStore(containerURL: nil)
        }
        return URLFilterPolicyStore {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
        }
    }
    
    @discardableResult
    func write(_ document: Data) throws(URLFilterPolicyStoreError) -> Bool {
        let fileURL = try fileURL()
        guard document.count <= SchemaLimits.maximumDocumentSize else {
            throw .tooLarge
        }
        let directoryURL = fileURL.deletingLastPathComponent()
        do {
            try prepareDirectory(directoryURL)
            if Self.currentBytes(at: fileURL) == document {
                // The bytes stay; the mode is made sure again in case an earlier write left another.
                try FileManager.default.setAttributes([.posixPermissions: Self.fileMode], ofItemAtPath: fileURL.path(percentEncoded: false))
                return false
            }
            try replace(fileURL, with: document, in: directoryURL)
            return true
        } catch {
            throw .writeFailed
        }
    }
    
    @discardableResult
    func remove() throws(URLFilterPolicyStoreError) -> Bool {
        let fileURL = try fileURL()
        do {
            // Removes a link or a FIFO itself and follows neither.
            try FileManager.default.removeItem(at: fileURL)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return false
        } catch {
            throw .removeFailed
        }
    }
    
    // MARK: - Private
    
    private func fileURL() throws(URLFilterPolicyStoreError) -> URL {
        guard let containerURL = resolveContainer() else {
            throw .containerUnavailable
        }
        return URLFilterPolicyLocation.fileURL(inContainer: containerURL)
    }
    
    private func prepareDirectory(_ directoryURL: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: Self.directoryMode]
        )
        // An existing directory keeps the mode it had, so set it again.
        try manager.setAttributes([.posixPermissions: Self.directoryMode], ofItemAtPath: directoryURL.path(percentEncoded: false))
    }
    
    /// Writes a temporary file created with the final mode, then swaps it in. The rename is atomic, so
    /// the extension reads the old document or the new one, never a mix.
    private func replace(_ fileURL: URL, with document: Data, in directoryURL: URL) throws {
        let manager = FileManager.default
        let temporaryURL = directoryURL.appending(path: "\(URLFilterPolicyLocation.fileName).\(UUID().uuidString).tmp", directoryHint: .notDirectory)
        guard manager.createFile(
            atPath: temporaryURL.path(percentEncoded: false),
            contents: document,
            attributes: [.posixPermissions: Self.fileMode]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            // `rename(2)` replaces the target in one step. `FileManager.replaceItemAt` can leave a moment
            // with no file, which the extension would read as "no policy" and so block nothing.
            guard rename(temporaryURL.path(percentEncoded: false), fileURL.path(percentEncoded: false)) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
            try manager.setAttributes([.posixPermissions: Self.fileMode], ofItemAtPath: fileURL.path(percentEncoded: false))
        } catch {
            try? manager.removeItem(at: temporaryURL)
            throw error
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
