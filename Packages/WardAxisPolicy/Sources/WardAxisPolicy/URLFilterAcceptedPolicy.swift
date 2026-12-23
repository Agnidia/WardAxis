//
//  URLFilterAcceptedPolicy.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The highest policy an extension accepted: its revision, the tag of the prefilter it compiles to, and
/// the document itself (ADR 0038 D3). The URL filter and the Safari extension each keep one of their
/// own (ADR 0043 D2).
///
/// Trust boundary: TB2. The policy file sits in the App Group container, where any member of the
/// group can write, so the file alone cannot say whether a document is newer than the last one, and
/// a refused document must not cost the filter the policy it already runs. This record is the
/// extension's own memory of both. It lives in the extension's private container, which no other
/// process can write. ``URLFilterPolicyReader/decide(for:accepted:existingTag:recordStorable:)``
/// refuses a document that is older than it, or equal and different, and serves the prefilter that
/// ``load(from:)`` rebuilt from the stored document in its place.
///
/// The `document` is the ``SchemaCodec`` encoding of the accepted policy, so it is bounded by
/// ``SchemaLimits/maximumDocumentSize`` and goes through the same decoder and compiler as the App
/// Group file when it is used.
public struct URLFilterAcceptedPolicy: Sendable, Equatable, Encodable {
    public let revision: Int64
    
    /// The ``URLFilterPrefilter/tag`` of the keywords the revision compiled to.
    public let tag: String
    
    /// The accepted policy at ``SchemaBody/currentVersion``, as ``SchemaCodec/encode(_:)`` writes it.
    public let document: Data
    
    public init(revision: Int64, tag: String, document: Data) {
        self.revision = revision
        self.tag = tag
        self.document = document
    }
    
    /// `nil` when `policy` cannot be written as a bounded document, so it cannot be kept.
    public init?(policy: SecurityPolicy, prefilter: URLFilterPrefilter) {
        guard let document = try? SchemaCodec.encode(policy) else {
            return nil
        }
        self.init(revision: policy.revision, tag: prefilter.tag, document: document)
    }
    
    /// The Base64 of a bounded document plus room for the two other fields. A bound keeps a damaged
    /// file from being read whole, and ``save(to:)`` never writes a record above it.
    static let maximumFileSize = (SchemaLimits.maximumDocumentSize + 2) / 3 * 4 + 1024
    static let maximumTagLength = 128
    
    /// What the record at a path says about the policy the extension already runs.
    public enum Loaded: Sendable, Equatable {
        /// No record: no policy was ever accepted.
        case none
        /// A record whose document yields `rebuilt`, the prefilter of the accepted policy. The
        /// record's `tag` is that prefilter's tag, so a build that compiles keywords differently still
        /// finds its own tag here.
        case accepted(URLFilterAcceptedPolicy, rebuilt: URLFilterPrefilter)
        /// A well-formed record with no document that still validates, such as one written before the
        /// document was kept, or one the current build no longer accepts. Its `revision` stays the
        /// lowest revision a document may have, and `tag` the one an equal revision must compile to.
        /// There is no policy to rebuild.
        case floor(revision: Int64, tag: String)
        /// A record exists and cannot be read as one, so the extension cannot tell what it accepted.
        case unreadable
        /// The system could not serve the read now. Nothing is known about the record, so it must be
        /// neither replaced nor believed absent.
        case unavailable
    }
    
    /// The policy of the stored document, or `nil` when the document is over its bound, no longer passes
    /// ``SchemaCodec`` or is not this revision. The stored bytes are never trusted to match the fields
    /// next to them.
    func policy() -> SecurityPolicy? {
        guard document.count <= SchemaLimits.maximumDocumentSize,
              let policy = try? SchemaCodec.decode(SecurityPolicy.self, from: document),
              policy.revision == revision
        else {
            return nil
        }
        return policy
    }
    
    /// The prefilter of ``policy()``, or `nil` when there is none or it does not compile. The tag is the
    /// compiler's, not the file's.
    func rebuilt() -> URLFilterPrefilter? {
        policy().flatMap { URLFilterPrefilter(policy: $0) }
    }
    
    /// What a decoded record is worth: the record with the tag the current build compiles its document
    /// to, or only its revision and tag as a floor.
    func classified() -> Loaded {
        guard let prefilter = rebuilt() else {
            return .floor(revision: revision, tag: tag)
        }
        return .accepted(URLFilterAcceptedPolicy(revision: revision, tag: prefilter.tag, document: document), rebuilt: prefilter)
    }
    
    /// What a record file holds, in the shape of the record before the document was kept as well.
    private struct Stored: Decodable {
        let revision: Int64
        let tag: String
        let document: Data?
    }

#if canImport(Darwin)
    /// The record's place in the calling extension's own Application Support directory, never in the App
    /// Group. `nil` when the system gives no such directory.
    public static func privateRecordURL() -> URL? {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            return nil
        }
        return support
            .appendingPathComponent(URLFilterPolicyLocation.directoryName, isDirectory: true)
            .appendingPathComponent("accepted-policy.json", isDirectory: false)
    }
#endif

    /// Reads the record under the rules of ``BoundedFileReader``. A file that is not a well-formed
    /// record is ``Loaded/unreadable``, never ``Loaded/none``: a damaged record must not read as a
    /// fresh start. A system fault is ``Loaded/unavailable``, never a damaged record.
    public static func load(from url: URL) -> Loaded {
        switch BoundedFileReader.read(at: url, maximum: maximumFileSize) {
        case .absent:
            return .none
        case .unreadable, .tooLarge:
            return .unreadable
        case .transient:
            return .unavailable
        case .data(let data):
            guard let stored = try? JSONDecoder().decode(Stored.self, from: data),
                  stored.revision > 0,
                  (1...maximumTagLength).contains(stored.tag.utf8.count)
            else {
                return .unreadable
            }
            return URLFilterAcceptedPolicy(revision: stored.revision, tag: stored.tag, document: stored.document ?? Data()).classified()
        }
    }
    
    /// Replaces the record at `url` in one step, with mode `0600`: a temporary file of its own, flushed,
    /// then renamed over the old one, and the directory flushed, so a reader sees the old record or the
    /// new one and never half of one. The parent directory is created with mode `0700`, and the
    /// temporary files an earlier crash left are removed. `false` when anything failed or when the
    /// record would be over ``maximumFileSize``, so a record that was saved always loads back; the old
    /// record then stays. Always `false` where the platform has no descriptor API.
    public func save(to url: URL) -> Bool {
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let encoder = JSONEncoder()
        // A slash in the Base64 would otherwise be escaped and could push the file over its bound.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), data.count <= Self.maximumFileSize else {
            return false
        }
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: PrivateFileMode.directory]
            )
        } catch {
            return false
        }
        Self.removeStaleTemporaries(of: url)
        let temporary = directory.appending(path: "\(url.lastPathComponent).\(UUID().uuidString).tmp", directoryHint: .notDirectory)
        let temporaryPath = temporary.path(percentEncoded: false)
        let descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(PrivateFileMode.file))
        guard descriptor >= 0 else {
            return false
        }
        let written = Self.writeAll(data, to: descriptor) && fsync(descriptor) == 0
        let closed = close(descriptor) == 0
        guard written, closed, rename(temporaryPath, url.path(percentEncoded: false)) == 0 else {
            unlink(temporaryPath)
            return false
        }
        Self.flushDirectory(directory)
        return true
#else
        _ = url
        return false
#endif
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    /// Best effort: a temporary file that stays costs disk space, nothing more.
    private static func removeStaleTemporaries(of url: URL) {
        let directory = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + "."
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else {
            return
        }
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".tmp") {
            unlink(directory.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false))
        }
    }
    
    /// Makes the rename durable. The record is already in place, so a failure changes nothing here.
    private static func flushDirectory(_ directory: URL) {
        let descriptor = open(directory.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else {
            return
        }
        _ = fsync(descriptor)
        close(descriptor)
    }
    
    private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        var offset = 0
        let bytes = [UInt8](data)
        while offset < bytes.count {
            let count = bytes[offset...].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                return false
            }
            offset += count
        }
        return true
    }
#endif
}
