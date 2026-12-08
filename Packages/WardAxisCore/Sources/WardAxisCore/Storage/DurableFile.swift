//
//  DurableFile.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The one rule for making a write survive a power loss, shared by every store that must
/// not come back older than what it reported as saved.
public enum DurableFile {
    /// Asks the device to write `descriptor`'s data out. On Darwin `fsync` stops at the drive's
    /// write cache, so `F_FULLFSYNC` comes first and `fsync` is the fallback for a file system
    /// that refuses it. Elsewhere `fsync` also flushes the drive's cache. `false` when neither
    /// call succeeds; `errno` is then the last call's, so a caller can report its cause.
    public static func flush(_ descriptor: Int32) -> Bool {
#if canImport(Darwin)
        if fcntl(descriptor, F_FULLFSYNC) == 0 {
            return true
        }
#endif
        return fsync(descriptor) == 0
    }
}
#endif
