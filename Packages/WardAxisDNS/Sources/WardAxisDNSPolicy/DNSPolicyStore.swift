//
//  DNSPolicyStore.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The last policy document the DNS proxy decided, kept in one file of the provider's own
/// container so a restart or a reboot enforces it without the app (ADR 0033 D6b).
///
/// Trust boundary: TB4, a file only root and the extension reach. It is still untrusted input at
/// start: it must be a regular file of 1 to ``maximumSize`` bytes, opened without following a
/// symbolic link, and no more than ``maximumSize`` bytes are read from the descriptor that was
/// checked. The bytes then pass the same bounded decode and validation as any document. A file that
/// cannot be taken reads as ``LoadResult/unreadable``, never as none, so a damaged file cannot open
/// the lookups. Only a missing file (`ENOENT`, `ENOTDIR`) reads as none.
///
/// A save writes a new file in the same directory (created exclusively, mode 0600), flushes it, and
/// renames it over the old one, so a reader sees the old document or the new one, never half of one.
/// The directory is flushed after the rename. A failed save leaves no temporary file behind. The
/// directory is kept at mode 0700. Every failure is a value of the closed ``Failure``, so no path or
/// OS text escapes into a log.
///
/// The file calls are POSIX. Where they are missing the store has no implementation and fails
/// closed: ``load()`` is ``LoadResult/unreadable`` and every write fails.
public struct DNSPolicyStore: Sendable {
    public enum LoadResult: Sendable, Equatable {
        /// No file: the provider starts on the audit baseline.
        case none
        /// The stored bytes, not yet decoded or validated.
        case document(ProviderPolicyDocument)
        /// A file exists, or cannot be ruled out, but cannot be taken: oversize, empty, not a regular
        /// file, or unreadable.
        case unreadable
    }
    
    public enum Failure: Error, Sendable, Equatable {
        /// The store has no location, or no file implementation on this platform.
        case unavailable
        /// A save of no bytes; an empty document is a ``DNSPolicyStore/remove()``.
        case empty
        case tooLarge
        case io
    }
    
    /// The largest file the store reads or writes; the schema's document bound.
    public static let maximumSize = SchemaLimits.maximumDocumentSize
    
    /// The name of the stored document inside a provider's directory.
    public static let fileName = "policy.json"
    
    /// The stored document of the provider whose directory is `directoryName`, inside its own
    /// Application Support directory `applicationSupport`, so each provider keeps one file.
    public static func fileURL(in applicationSupport: URL, directoryName: String) -> URL {
        applicationSupport
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName)
    }
    
    private let fileURL: URL?
    
    /// `nil` makes a store with no location: ``load()`` is ``LoadResult/unreadable`` and the writes fail, so
    /// a provider whose container cannot be found fails closed.
    public init(fileURL: URL?) {
        self.fileURL = fileURL
    }
}

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)

private let filePermissions = mode_t(PrivateFileMode.file)
private let directoryPermissions = mode_t(PrivateFileMode.directory)

public extension DNSPolicyStore {
    func load() -> LoadResult {
        guard let path = fileURL?.path else { return .unreadable }
        var status = stat()
        guard lstat(path, &status) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .none : .unreadable
        }
        guard Self.isRegular(status) else { return .unreadable }
        // Without following a link, without blocking on a device or pipe a swap put there.
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .unreadable }
        defer { close(descriptor) }
        // The checked object is the one read: the type and size come from the open descriptor.
        guard fstat(descriptor, &status) == 0, Self.isRegular(status),
              status.st_size > 0, status.st_size <= off_t(Self.maximumSize)
        else {
            return .unreadable
        }
        // One byte more than the bound, so a file that grew since the check is still refused.
        guard let bytes = Self.readBytes(descriptor, atMost: Self.maximumSize + 1),
              !bytes.isEmpty, bytes.count <= Self.maximumSize
        else {
            return .unreadable
        }
        return .document(.document(bytes))
    }
    
    /// Replaces the stored document with `document`, which the caller has already decided.
    func save(_ document: Data) throws(Failure) {
        guard let path = fileURL?.path else { throw .unavailable }
        guard !document.isEmpty else { throw .empty }
        guard document.count <= Self.maximumSize else { throw .tooLarge }
        let directory = fileURL?.deletingLastPathComponent().path ?? ""
        let temporary = "\(directory)/.\(fileURL?.lastPathComponent ?? "policy").\(UUID().uuidString).tmp"
        do {
            try Self.prepareDirectory(directory)
            try Self.writeNewFile(temporary, document)
            guard rename(temporary, path) == 0 else { throw Failure.io }
            try Self.flushDirectory(directory)
        } catch {
            // After a successful rename the temporary name is gone and this fails harmlessly.
            unlink(temporary)
            throw .io
        }
    }
    
    /// Removes the stored document. A missing file is success: the goal is no file.
    func remove() throws(Failure) {
        guard let path = fileURL?.path else { throw .unavailable }
        guard unlink(path) == 0 else {
            // Already gone: the goal is met, and there is nothing to flush.
            if errno == ENOENT {
                return
            }
            throw .io
        }
        // The removal must survive a crash, or the old policy would come back at the next start.
        try Self.flushDirectory(fileURL?.deletingLastPathComponent().path ?? "")
    }
    
    /// Leaves an empty file, which ``load()`` reads as ``LoadResult/unreadable``: the next start blocks
    /// every query. For a document that was refused but could not be saved, so that a restart cannot go
    /// back to an older, more open policy. Creates the file when none exists.
    func truncate() throws(Failure) {
        guard let path = fileURL?.path else { throw .unavailable }
        do {
            try Self.prepareDirectory(fileURL?.deletingLastPathComponent().path ?? "")
            let descriptor = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, filePermissions)
            guard descriptor >= 0 else { throw Failure.io }
            defer { close(descriptor) }
            guard fchmod(descriptor, filePermissions) == 0, DurableFile.flush(descriptor) else { throw Failure.io }
        } catch {
            throw .io
        }
    }
    
    // MARK: - File calls
    
    private static func isRegular(_ status: stat) -> Bool {
        (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    }
    
    private static func readBytes(_ descriptor: Int32, atMost limit: Int) -> Data? {
        var bytes = Data(count: limit)
        var total = 0
        while total < limit {
            let count = bytes.withUnsafeMutableBytes { buffer in
                read(descriptor, buffer.baseAddress! + total, limit - total)
            }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                return nil
            }
            if count == 0 {
                break
            }
            total += count
        }
        return Data(bytes.prefix(total))
    }
    
    /// Creates `path` and every directory above it; the last one is then set to mode 0700 whether it
    /// was created now or existed.
    private static func prepareDirectory(_ path: String) throws(Failure) {
        do {
            try FileManager.default.createDirectory(
                atPath: path,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: Int(directoryPermissions)]
            )
        } catch {
            throw .io
        }
        guard chmod(path, directoryPermissions) == 0 else { throw .io }
    }
    
    /// A new file that must not exist yet, written whole and flushed before it is closed.
    private static func writeNewFile(_ path: String, _ document: Data) throws(Failure) {
        let descriptor = open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, filePermissions)
        guard descriptor >= 0 else { throw .io }
        defer { close(descriptor) }
        // The process umask may have cleared bits of the creation mode.
        guard fchmod(descriptor, filePermissions) == 0 else { throw .io }
        var written = 0
        while written < document.count {
            let count = document.withUnsafeBytes { buffer in
                write(descriptor, buffer.baseAddress! + written, document.count - written)
            }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                throw .io
            }
            written += count
        }
        guard DurableFile.flush(descriptor) else { throw .io }
    }
    
    private static func flushDirectory(_ path: String) throws(Failure) {
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw .io }
        defer { close(descriptor) }
        guard DurableFile.flush(descriptor) else { throw .io }
    }
}

#else

public extension DNSPolicyStore {
    func load() -> LoadResult {
        .unreadable
    }
    
    func save(_ document: Data) throws(Failure) {
        guard !document.isEmpty else { throw .empty }
        throw .unavailable
    }
    
    func remove() throws(Failure) {
        throw .unavailable
    }
    
    func truncate() throws(Failure) {
        throw .unavailable
    }
}

#endif
