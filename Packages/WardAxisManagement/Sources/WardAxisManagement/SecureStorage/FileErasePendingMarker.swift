//
//  FileErasePendingMarker.swift
//
//  Created on 12.10.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// An ``ErasePendingMarkerProtocol`` kept as one empty file, set while the file exists.
///
/// Every `isSet` read is a fresh `stat`. The file name is outside the data-protection content key, so a
/// launch before first unlock reads the true state.
public struct FileErasePendingMarker: ErasePendingMarkerProtocol {
    static let fileName = "erase-pending"
    static let directoryName = "Vault"
    
    /// The directory that holds the marker file. `set()` creates it when needed.
    let directory: URL
    private let fileURL: URL
    
    /// - Parameter directory: Tests pass a throwaway directory, so they never
    ///   touch the app's own marker.
    public init(directory: URL) {
        self.directory = directory
        fileURL = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
    }
    
    /// The marker for the main bundle: `<Application Support>/<bundle identifier>/Vault`,
    /// or under Caches on tvOS.
    ///
    /// On tvOS a purge of Caches only brings back the pre-marker behaviour for
    /// the one erased item; a volatile marker would lose the flag on every relaunch.
    public static func live() -> any ErasePendingMarkerProtocol {
        live(in: AppStorageLocation.liveBase, bundleIdentifier: Bundle.main.bundleIdentifier)
    }
    
    /// The marker under `base`, in a folder named by `bundleIdentifier`, which keeps apps apart.
    ///
    /// - Returns: A ``VolatileErasePendingMarker`` when `bundleIdentifier` is unusable. A fixed fallback
    ///   folder would share the path, and the matching store then holds no item to guard
    ///   (``UnavailableItemStore``).
    public static func live(in base: URL, bundleIdentifier: String?) -> any ErasePendingMarkerProtocol {
        guard let directory = directory(in: base, bundleIdentifier: bundleIdentifier) else {
            return VolatileErasePendingMarker()
        }
        return Self(directory: directory)
    }
    
    /// `<base>/<bundleIdentifier>/Vault`, or `nil` for an unsafe identifier.
    static func directory(in base: URL, bundleIdentifier: String?) -> URL? {
        AppStorageLocation.directory(directoryName, in: base, bundleIdentifier: bundleIdentifier)
    }
    
    public var isSet: Bool {
        FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false))
    }
    
    public func set() throws(SecureItemStoreError) {
        do {
            try createFile()
        } catch {
            throw .markerUnavailable
        }
    }
    
    public func clear() throws(SecureItemStoreError) {
        do {
            try removeFile()
        } catch {
            throw .markerUnavailable
        }
    }
    
    /// The throwing form of `set()`. New files and directory entries are flushed before the caller
    /// deletes the Keychain item, so a power loss during the delete still leaves the marker.
    ///
    /// The file stays in backups: a restored `ThisDeviceOnly` item needs the marker back with it.
    func createFile() throws {
        let created = Self.missingDirectories(upTo: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A new directory's own entry lives in its parent. These run before the
        // write, because a later call finds the directories and skips them. A
        // failure still lets the write run: an unflushed marker guards every
        // launch short of a power loss, and no marker guards none.
        var parentFlushError: any Error?
        for newDirectory in created {
            do {
                try Self.flush(newDirectory.deletingLastPathComponent(), isDirectory: true)
            } catch {
                parentFlushError = parentFlushError ?? error
            }
        }
        try Data().write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try Self.flush(fileURL, isDirectory: false)
        try Self.flush(directory, isDirectory: true)
        if let parentFlushError {
            throw parentFlushError
        }
    }
    
    /// The throwing form of `clear()`. A missing file is success.
    func removeFile() throws {
        // Nothing removed, nothing to flush; the directory may not exist either.
        guard try AppStorageLocation.removeItemIfPresent(at: fileURL) else {
            return
        }
        try Self.flush(directory, isDirectory: true)
    }
    
    /// `directory` and each ancestor that does not exist yet, deepest first.
    static func missingDirectories(upTo directory: URL) -> [URL] {
        var missing: [URL] = []
        var cursor = directory
        // The root always exists, so the walk ends there at the latest.
        while !FileManager.default.fileExists(atPath: cursor.path(percentEncoded: false)) {
            missing.append(cursor)
            cursor = cursor.deletingLastPathComponent()
        }
        return missing
    }
    
    /// Flushes `url` to storage through a descriptor that refuses a link or a
    /// FIFO in its place, so a planted object can neither redirect nor stall the
    /// sync.
    static func flush(_ url: URL, isDirectory: Bool) throws {
        var path = url.path(percentEncoded: false)
        // O_NOFOLLOW checks only the last component, and a trailing slash would
        // resolve a link there anyway.
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        // O_NONBLOCK: a FIFO otherwise blocks the open until a writer appears.
        let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW | (isDirectory ? O_DIRECTORY : 0)
        let descriptor = open(path, flags)
        guard descriptor >= 0 else {
            throw posixError()
        }
        defer { close(descriptor) }
        // A FIFO accepts the sync calls below and reports success, so the file is
        // refused here when it cannot seek (ESPIPE). Reading its type from the
        // descriptor's attributes would add a required-reason API.
        if !isDirectory, lseek(descriptor, 0, SEEK_CUR) == -1 {
            throw posixError()
        }
#if canImport(Darwin)
        // fsync alone leaves the data in the drive's write cache. Some file
        // systems refuse F_FULLFSYNC, so fsync is the fallback.
        if fcntl(descriptor, F_FULLFSYNC) == -1, fsync(descriptor) == -1 {
            throw posixError()
        }
#else
        // Linux fsync also flushes the drive's write cache.
        if fsync(descriptor) == -1 {
            throw posixError()
        }
#endif
    }
    
    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
