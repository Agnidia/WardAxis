//
//  BoundedFileReader.swift
//
//  Created on 09.12.2026.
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

/// Reads a file that another process may write, without trusting its path, its type or its size.
///
/// Trust boundary: the App Group container (TB2). Its members can replace a file with a symbolic link,
/// a FIFO or a file that grows while it is read. One descriptor is opened without following a link
/// and without blocking, its type and size are read from that descriptor, and the bytes come from the
/// same descriptor, so nothing swapped in after the open is read. This closes the swap between a
/// check and a read; it does not make a read of a file that is rewritten in place consistent, which
/// the callers cover by replacing a file with an atomic rename.
public enum BoundedFileReader {
    public enum Result: Sendable, Equatable {
        /// No file at the path.
        case absent
        /// Not a regular file, a link, not readable, or a failed read. The path may be a directory,
        /// a FIFO or a socket.
        case unreadable
        /// The system could not serve the read now (permission, descriptor limits or an I/O error),
        /// which says nothing about the file. A caller must not treat it as a damaged file.
        case transient
        /// Over `maximum` bytes, by its size or by the bytes read.
        case tooLarge
        case data(Data)
    }
    
    /// At most `maximum` bytes. Never follows a symbolic link, never blocks on a FIFO, and holds no
    /// descriptor after it returns. Where the platform has no descriptor API the result is
    /// ``Result/unreadable``, so nothing is accepted that was not read under these rules.
    public static func read(at url: URL, maximum: Int) -> Result {
        read(at: url, maximum: maximum, afterStat: {})
    }
    
    /// `afterStat` runs between the size check and the read: the seam for a file that grows in between.
    static func read(at url: URL, maximum: Int, afterStat: () -> Void) -> Result {
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        guard maximum >= 0 else {
            return .unreadable
        }
        var descriptor: Int32
        repeat {
            descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else {
            return failure(errno: errno)
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return .unreadable
        }
        guard info.st_size >= 0, UInt64(info.st_size) <= UInt64(maximum) else {
            return .tooLarge
        }
        afterStat()
        return readBounded(descriptor, maximum: maximum)
#else
        _ = (url, maximum, afterStat)
        return .unreadable
#endif
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    /// Only the errors that say nothing about the file are ``Result/transient``; a link, a wrong
    /// type or a bad path stay ``Result/unreadable``.
    private static func failure(errno code: Int32) -> Result {
        switch code {
        case ENOENT:
            .absent
        case EACCES, EPERM, EMFILE, ENFILE, EIO:
            .transient
        default:
            .unreadable
        }
    }
    
    /// Reads `maximum` bytes plus one, so a file that grew after the size check is refused instead of read whole.
    private static func readBounded(_ descriptor: Int32, maximum: Int) -> Result {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while data.count <= maximum {
            let wanted = min(buffer.count, maximum + 1 - data.count)
            let count = buffer.withUnsafeMutableBytes { systemRead(descriptor, $0.baseAddress, wanted) }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                return failure(errno: errno)
            }
            if count == 0 {
                return .data(data)
            }
            data.append(contentsOf: buffer[0..<count])
        }
        return .tooLarge
    }
#endif
}

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
/// At file scope, because ``BoundedFileReader/read(at:maximum:)`` would shadow the C function inside the type.
private func systemRead(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    read(descriptor, buffer, count)
}
#endif
