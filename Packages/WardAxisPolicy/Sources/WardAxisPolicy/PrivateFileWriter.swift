//
//  PrivateFileWriter.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Replaces and removes small owner-only files whose path another process may have tampered with.
///
/// Neither call follows a link or opens what is at the path. A write is not flushed to the disk, so
/// a file that must survive a power loss needs its own writer.
public enum PrivateFileWriter {
    /// Creates `directory` with ``PrivateFileMode/directory``, and sets the mode again on an existing one.
    /// Throws when it is a link, which would move the write and the new mode to a place of another
    /// process's choice. One that is swapped in after this check is not seen.
    public static func prepareDirectory(_ directory: URL) throws {
        let manager = FileManager.default
        // Without the trailing slash of a directory URL, which would follow the link.
        let item = directory.deletingLastPathComponent().appendingPathComponent(directory.lastPathComponent, isDirectory: false)
        guard (try? manager.destinationOfSymbolicLink(atPath: item.path(percentEncoded: false))) == nil else {
            throw CocoaError(.fileWriteUnknown)
        }
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: PrivateFileMode.directory]
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
        try manager.setAttributes(attributes, ofItemAtPath: directory.path(percentEncoded: false))
    }
    
    /// Swaps `data` in at `file` with ``PrivateFileMode/file``. A reader sees the old file or the new one,
    /// never a mix and never no file. Always throws where the platform has no `rename(2)`.
    public static func replace(_ file: URL, with data: Data) throws {
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let manager = FileManager.default
        let temporary = file.deletingLastPathComponent()
            .appendingPathComponent("\(file.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: false)
        do {
            guard manager.createFile(
                atPath: temporary.path(percentEncoded: false),
                contents: data,
                attributes: [.posixPermissions: PrivateFileMode.file]
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
            // `FileManager.replaceItemAt` can leave a moment with no file, which a reader takes for "none".
            guard rename(temporary.path(percentEncoded: false), file.path(percentEncoded: false)) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
#else
        _ = (file, data)
        throw CocoaError(.featureUnsupported)
#endif
    }
    
    /// Removes only an empty directory at `file`, which would stop ``replace(_:with:)``. It never walks a
    /// tree, so a planted one cannot hold the caller up.
    static func removeEmptyDirectory(at file: URL) {
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        _ = rmdir(file.path(percentEncoded: false))
#endif
    }
    
    /// Removes a link or a FIFO itself. `false` when nothing was there.
    @discardableResult
    public static func removeIfPresent(_ file: URL) throws -> Bool {
        do {
            try FileManager.default.removeItem(at: file)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return false
        }
    }
}
