//
//  ConsentStore.swift
//
//  Created on 16.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy
import WardAxisTelemetry

/// Keeps the consent records in `<Application Support>/<bundle identifier>/Consent/consent.json`.
///
/// Trust boundary: TB2, the app's own container. On iOS and tvOS the file goes with the app, and it is
/// kept out of backups, so a restore to another device asks again; a macOS container outlives the app
/// (ADR 0041 D2). The file is not trusted:
/// it is read through `BoundedFileReader` (no link followed, regular file only, bounded), decoded into
/// typed records, and anything else, including an unknown schema, reads as no consent. A write is a
/// `0600` temporary file renamed over the old one, in a `0700` directory.
actor ConsentStore: ConsentServiceProtocol {
    static let maximumFileSize = 4096
    static let schemaVersion = 1
    static let fileName = "consent.json"
    
    private static let directoryMode = PrivateFileMode.directory
    private static let fileMode = PrivateFileMode.file
    private static let logger = Log(category: .storage)
    
    private struct Record: Codable, Equatable {
        var copyRevision: Int
        var grantedAt: Date
    }
    
    private struct Document: Codable, Equatable {
        var schemaVersion: Int
        var records: [ConsentComponent: Record]
    }
    
    private let directoryURL: URL?
    private var subscribers: [UUID: AsyncStream<Void>.Continuation] = [:]
    
    /// `directoryURL` holds the file; `nil` makes every read report no consent and every write fail.
    init(directoryURL: URL?) {
        self.directoryURL = directoryURL
    }
    
    /// The store of `bundle`. A missing or unsafe bundle identifier gets no directory, not a shared one.
    static func live(bundle: Bundle) -> ConsentStore {
        ConsentStore(directoryURL: liveDirectory(bundleIdentifier: bundle.bundleIdentifier))
    }
    
    static func liveDirectory(bundleIdentifier: String?) -> URL? {
        guard let bundleIdentifier, isSinglePathComponent(bundleIdentifier) else {
            return nil
        }
        return liveBase
            .appending(path: bundleIdentifier, directoryHint: .isDirectory)
            .appending(path: "Consent", directoryHint: .isDirectory)
    }
    
    // MARK: - ConsentServiceProtocol
    
    func hasConsent(for component: ConsentComponent) -> Bool {
        currentRecords().contains(component)
    }
    
    func granted() -> Set<ConsentComponent> {
        currentRecords()
    }
    
    func grant(_ component: ConsentComponent) throws(ConsentError) {
        var document = readDocument() ?? Document(schemaVersion: Self.schemaVersion, records: [:])
        document.records[component] = Record(copyRevision: component.copyRevision, grantedAt: .now)
        try write(document)
        publishChange()
    }
    
    func withdraw(_ component: ConsentComponent) throws(ConsentError) {
        try removeRecord(component)
        publishChange()
    }
    
    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }
    
    // MARK: - Private
    
    private func removeRecord(_ component: ConsentComponent) throws(ConsentError) {
        guard var document = readDocument() else {
            // An unreadable file grants nothing; remove it so that it cannot become readable later.
            try removeFile()
            return
        }
        guard document.records.removeValue(forKey: component) != nil else {
            return
        }
        if document.records.isEmpty {
            try removeFile()
            return
        }
        do {
            try write(document)
        } catch {
            // Fail closed: losing every consent asks again; keeping this one would let the gate pass.
            try removeFile()
        }
    }
    
    private func publishChange() {
        subscribers.values.forEach { $0.yield() }
    }
    
    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }
    
    private func currentRecords() -> Set<ConsentComponent> {
        guard let document = readDocument() else {
            return []
        }
        return Set(document.records.compactMap { component, record in
            record.copyRevision == component.copyRevision ? component : nil
        })
    }
    
    private func readDocument() -> Document? {
        guard let fileURL else {
            return nil
        }
        switch BoundedFileReader.read(at: fileURL, maximum: Self.maximumFileSize) {
        case .absent:
            return nil
        case .data(let data):
            guard let document = try? JSONDecoder().decode(Document.self, from: data),
                  document.schemaVersion == Self.schemaVersion
            else {
                Self.logger.warning("Consent file refused: undecodable or unknown schema", privacy: .public)
                return nil
            }
            return document
        case .unreadable, .transient, .tooLarge:
            Self.logger.warning("Consent file refused: not a readable regular file within the size limit", privacy: .public)
            return nil
        }
    }
    
    private var fileURL: URL? {
        directoryURL?.appending(path: Self.fileName, directoryHint: .notDirectory)
    }
    
    private func write(_ document: Document) throws(ConsentError) {
        guard let directoryURL, let fileURL else {
            throw .storageUnavailable
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let manager = FileManager.default
        let temporaryURL = directoryURL.appending(path: "\(Self.fileName).\(UUID().uuidString).tmp", directoryHint: .notDirectory)
        do {
            let data = try encoder.encode(document)
            guard data.count <= Self.maximumFileSize else {
                throw CocoaError(.fileWriteUnknown)
            }
            try manager.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: Self.directoryMode])
            // `createDirectory` leaves the mode of an existing directory as it was.
            try manager.setAttributes([.posixPermissions: Self.directoryMode], ofItemAtPath: directoryURL.path(percentEncoded: false))
            var backup = URLResourceValues()
            backup.isExcludedFromBackup = true
            var excludedURL = directoryURL
            try excludedURL.setResourceValues(backup)
            guard manager.createFile(atPath: temporaryURL.path(percentEncoded: false), contents: data, attributes: [.posixPermissions: Self.fileMode]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            // `rename(2)` replaces a link at the target instead of writing through it.
            guard rename(temporaryURL.path(percentEncoded: false), fileURL.path(percentEncoded: false)) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            try? manager.removeItem(at: temporaryURL)
            Self.logger.error("Consent write failed", privacy: .public)
            throw .writeFailed
        }
    }
    
    private func removeFile() throws(ConsentError) {
        guard let fileURL else {
            throw .storageUnavailable
        }
        do {
            // Removes a link itself and never follows it.
            try FileManager.default.removeItem(at: fileURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            Self.logger.error("Consent removal failed", privacy: .public)
            throw .removeFailed
        }
    }
    
    /// tvOS gives an app no persistent storage outside Caches. A purge there reads as no consent, which
    /// asks the user again and turns nothing on.
    private static var liveBase: URL {
#if os(tvOS)
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
#else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
#endif
    }
    
    /// The bundle identifier character set has no separator, and a leading letter or digit rules out
    /// `.` and `..`, so the identifier cannot move the path out of the base directory.
    private static func isSinglePathComponent(_ identifier: String) -> Bool {
        FieldRules.isBundleIdentifier(identifier)
    }
}
