//
//  URLFilterControlProvider.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import ExtensionFoundation
import Foundation
import NetworkExtension
import Synchronization
import WardAxisPolicy
import WardAxisTelemetry

/// The URL filter control provider: it hands the system the Bloom prefilter of the saved policy
/// (ADR 0038 D3). The system checks each URL against it and asks the PIR server only on a hit, so
/// this code never sees a URL and decides nothing on the request path.
///
/// Trust boundary: TB2. The policy file lives in the App Group container, which any member of the
/// group can write, so it is untrusted until `URLFilterPolicyReader` has bounded, decoded and
/// validated it, and its revision is weighed against the highest one this extension accepted. That
/// record, with the accepted document itself, is kept in the extension's own container, outside the
/// group, so a member can neither lower it nor take the policy out of it.
///
/// `fetchPrefilter` does not throw for a bad document. The system takes a throw as a plugin failure,
/// ends the session and deletes the prefilter it holds, so a refused, replayed, downgraded or deleted
/// document would stop the filter for as long as it stays there. The extension serves the policy it
/// already runs instead: `nil` when the system holds that prefilter, else one rebuilt from its own
/// copy. No file and no accepted policy mean none was ever saved: the empty prefilter, which blocks
/// nothing and loses nothing. Where there is no copy to rebuild but the system holds a prefilter, the
/// answer is `nil`, because only this extension ever gave it one. It throws only when it has nothing
/// to serve and the system holds nothing: no private directory, or a private record that cannot be
/// read now or cannot serve a policy while the document is not acceptable. The log carries fixed
/// reasons and counts, never a host, URL, tag or document byte.
@main
struct URLFilterControlProvider: NEURLFilterControlProvider {
    /// What the provider throws when it cannot say which policy it runs on.
    enum ProviderError: Error {
        case noPrivateDirectory
        case prefilterNotWritten
    }
    
    /// Info.plist key of the App Group identifier, which the xcconfig sets per platform.
    private static let appGroupInfoKey = "WardAxisAppGroupIdentifier"
    private static let privateDirectoryName = "URLFilter"
    private static let acceptedRecordFileName = "accepted-policy.json"
    private static let prefilterDirectoryName = "URLFilterPrefilter"
    
    /// The system may hold the previous file while it reads the new one, so the newest of the earlier
    /// files stays.
    private static let prefilterFilesKept = 2
    
    /// One fetch at a time: the record and the prefilter files are read and replaced together.
    private static let fetchLock = Mutex<Void>(())
    
    init() {
        // The `filter` category is on in this process, whatever the build's logging preset sets, so
        // a refused policy is written. The lines hold no host, URL or document byte.
        Log.enable(.filter)
    }
    
    func start() async throws {
        Log(category: .filter).info("URL filter provider started", privacy: .public)
    }
    
    func stop(reason _: NEProviderStopReason) async throws {
        Log(category: .filter).info("URL filter provider stopped", privacy: .public)
    }
    
    func fetchPrefilter(existingPrefilterTag: String?) async throws -> NEURLFilterPrefilter? {
        let log = Log(category: .filter)
        return try Self.fetchLock.withLock { _ in
            try Self.fetch(existingPrefilterTag: existingPrefilterTag, log: log)
        }
    }
    
    private static func fetch(existingPrefilterTag: String?, log: Log) throws -> NEURLFilterPrefilter? {
        guard let recordURL = acceptedRecordURL() else {
            // Nothing can be read or stored, so nothing is adopted. A prefilter the system holds stays.
            log.error("URL filter prefilter kept: no private directory", privacy: .public)
            guard existingPrefilterTag != nil else {
                throw ProviderError.noPrivateDirectory
            }
            return nil
        }
        let accepted = URLFilterAcceptedPolicy.load(from: recordURL)
        let outcome = readDocument(log: log)
        var decision = try decide(outcome, accepted: accepted, existingTag: existingPrefilterTag, log: log)
        // Stored before the prefilter is handed over: a record that is not stored is not adopted over
        // a policy the extension already runs, and is adopted unrecorded when it runs none.
        if let record = decision.record, !record.save(to: recordURL) {
            decision = try decide(outcome, accepted: accepted, existingTag: existingPrefilterTag, recordStorable: false, log: log)
        }
        if let reason = decision.reason {
            log.error("URL filter serves the \(decision.source.logDescription): \(reason.logDescription)", privacy: .public)
        }
        guard let prefilter = decision.prefilter else {
            log.debug("URL filter prefilter unchanged", privacy: .public)
            return nil
        }
        log.info("URL filter prefilter built: \(prefilter.bitCount) bits, \(prefilter.hashCount) hashes", privacy: .public)
        return NEURLFilterPrefilter(
            data: bitsData(prefilter.bits, log: log),
            tag: prefilter.tag,
            bitCount: prefilter.bitCount,
            hashCount: prefilter.hashCount,
            murmurSeed: prefilter.murmurSeed
        )
    }
    
    /// A file keeps the bits out of the extension's memory, as Apple recommends. When it cannot be
    /// written, the bits go inline: at most 29,446 bytes, so the filter runs instead of stopping.
    private static func bitsData(_ bits: [UInt8], log: Log) -> NEURLFilterPrefilter.PrefilterData {
        do {
            return try .temporaryFilepath(writeBits(bits))
        } catch {
            log.error("URL filter prefilter bits passed inline: \(Log.safeName(of: error))", privacy: .public)
            return .smallFilter(Data(bits))
        }
    }
    
    /// An App Group the entitlement does not grant is an unreadable document, not a reason to stop.
    private static func readDocument(log: Log) -> URLFilterPolicyReader.Outcome {
        guard let container = appGroupContainer() else {
            log.error("URL filter policy file not read: no App Group container", privacy: .public)
            return .refused(.unreadable)
        }
        return URLFilterPolicyReader.read(at: URLFilterPolicyLocation.fileURL(inContainer: container))
    }
    
    private static func decide(
        _ outcome: URLFilterPolicyReader.Outcome,
        accepted: URLFilterAcceptedPolicy.Loaded,
        existingTag: String?,
        recordStorable: Bool = true,
        log: Log
    ) throws -> URLFilterPolicyReader.Decision {
        do throws(URLFilterPolicyReader.Refusal) {
            return try URLFilterPolicyReader.decide(for: outcome, accepted: accepted, existingTag: existingTag, recordStorable: recordStorable)
        } catch {
            log.error("URL filter has no policy to serve: \(error.logDescription)", privacy: .public)
            throw error
        }
    }
    
    /// `nil` when the Info.plist names no group or the entitlement does not grant it.
    private static func appGroupContainer() -> URL? {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: appGroupInfoKey) as? String, !identifier.isEmpty else {
            return nil
        }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
    
    /// The record sits in this extension's own Application Support directory, never in the App Group.
    private static func acceptedRecordURL() -> URL? {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            return nil
        }
        return support
            .appendingPathComponent(privateDirectoryName, isDirectory: true)
            .appendingPathComponent(acceptedRecordFileName, isDirectory: false)
    }
    
    /// Passes the bits as a file, as Apple recommends for memory. The directory is private to the
    /// extension. Each fetch writes a file of its own name, so a file the system still reads is never
    /// overwritten, and the files older than ``prefilterFilesKept`` are removed.
    private static func writeBits(_ bits: [UInt8]) throws -> URL {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(prefilterDirectoryName, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        removeOldPrefilters(in: directory, keeping: prefilterFilesKept - 1)
        let file = directory.appendingPathComponent("prefilter-\(UUID().uuidString).bin", isDirectory: false)
        guard manager.createFile(atPath: file.path(percentEncoded: false), contents: Data(bits), attributes: [.posixPermissions: 0o600]) else {
            throw ProviderError.prefilterNotWritten
        }
        return file
    }
    
    /// Best effort: a file that stays costs disk space, nothing more.
    private static func removeOldPrefilters(in directory: URL, keeping count: Int) {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else {
            return
        }
        let newestFirst = files.sorted {
            let lhs = (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            return lhs > rhs
        }
        for file in newestFirst.dropFirst(count) {
            try? manager.removeItem(at: file)
        }
    }
}
