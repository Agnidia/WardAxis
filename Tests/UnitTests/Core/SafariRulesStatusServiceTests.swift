//
//  SafariRulesStatusServiceTests.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisPolicy
@testable import WardAxis

/// Trust boundary: TB2. Any App Group member can write, delete or replace the Safari extension's report,
/// so these tests pin that only a well-formed report is shown, that a planted file is never taken for
/// "no report", and that a read changes nothing.
@Suite("Safari rules status service")
struct SafariRulesStatusServiceTests {
    private static let since = Date(timeIntervalSince1970: 1_800_000_000)

    private static let serving = SafariRulesStatus(
        state: .serving,
        revision: 7,
        ruleCount: 2,
        installation: .installed,
        since: since,
        checkedAt: since + 60
    )

    /// The bound of ADR 0044 D4.
    private static let maximumReportSize = 4 * 1024

    /// Written as the extension writes it.
    private func store(_ status: SafariRulesStatus, in container: TemporaryAppGroupContainer) throws {
        try SafariRulesStatus.update(at: container.statusFile) { _ in status }
    }

    private func plant(_ data: Data, in container: TemporaryAppGroupContainer) throws {
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        try data.write(to: container.statusFile)
    }

    private func read(_ container: TemporaryAppGroupContainer) async -> SafariRulesStatusReading {
        await SafariRulesStatusService(containerURL: container.url).read()
    }

    private final class ResolutionCount: Sendable {
        private let count = Mutex(0)

        var value: Int {
            count.withLock { $0 }
        }

        func next(_ url: URL?) -> URL? {
            count.withLock { $0 += 1 }
            return url
        }
    }

#if os(tvOS)

    // MARK: - tvOS

    @Test
    func `tvOS has no Safari, so it has no report, whatever the disk holds`() async throws {
        let container = try TemporaryAppGroupContainer()
        let resolutions = ResolutionCount()
        let root = container.url
        let service = SafariRulesStatusService { resolutions.next(root) }

        #expect(await service.read() == .notReported)
        try store(Self.serving, in: container)
        #expect(await service.read() == .notReported)
        try plant(Data("damaged".utf8), in: container)
        #expect(await service.read() == .notReported)
        #expect(await SafariRulesStatusService(containerURL: nil).read() == .notReported)
        #expect(resolutions.value == 0)
    }
#else

    // MARK: - Reports

    @Test
    func `Without a report file, nothing is reported`() async throws {
        let container = try TemporaryAppGroupContainer()

        #expect(await read(container) == .notReported)
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        #expect(await read(container) == .notReported)
    }

    @Test(arguments: [
        SafariRulesStatus(state: .serving, revision: 7, ruleCount: 2, installation: .pending, since: since, checkedAt: since),
        SafariRulesStatus(state: .serving, revision: 6, ruleCount: 1, issue: .overflow, installation: .installed, since: since, checkedAt: since + 60),
        SafariRulesStatus(state: .withdrawn, installation: .failed, since: since, checkedAt: since),
        SafariRulesStatus(state: .noPolicy, since: since, checkedAt: since),
        SafariRulesStatus(state: .kept, issue: .policyRefused, since: since, checkedAt: since + 60)
    ])
    func `A report the extension stored is read as it was written`(status: SafariRulesStatus) async throws {
        let container = try TemporaryAppGroupContainer()
        try store(status, in: container)

        #expect(await read(container) == .reported(status))
    }

    @Test
    func `Each read sees the file as it is at that moment`() async throws {
        let container = try TemporaryAppGroupContainer()
        let service = SafariRulesStatusService(containerURL: container.url)

        #expect(await service.read() == .notReported)
        try store(Self.serving, in: container)
        #expect(await service.read() == .reported(Self.serving))
        try plant(Data("damaged".utf8), in: container)
        #expect(await service.read() == .unreadable)
        try FileManager.default.removeItem(at: container.statusFile)
        #expect(await service.read() == .notReported)
    }

    // MARK: - Damaged and contradictory reports

    @Test(arguments: [
        "",
        "not json",
        "{}",
        #"{"body":{},"schema":"wardaxis.safari-rules-status","schemaVersion":1}"#,
        #"{"schema":"wardaxis.security-policy","schemaVersion":1}"#
    ])
    func `A damaged report is unreadable`(text: String) async throws {
        let container = try TemporaryAppGroupContainer()
        try plant(Data(text.utf8), in: container)

        #expect(await read(container) == .unreadable)
    }

    /// One edit to a valid report, so the report fails for that edit alone.
    @Test(arguments: [
        (#""state":"serving""#, #""state":"noPolicy""#),
        (#""state":"serving""#, #""state":"withdrawn""#),
        (#""state":"serving""#, #""state":"kept""#),
        (#""state":"serving""#, #""state":"disabled""#),
        (#""installation":"installed","#, ""),
        (#""revision":7,"#, ""),
        (#""revision":7,"#, #""revision":0,"#),
        (#""ruleCount":2,"#, ""),
        (#""ruleCount":2,"#, #""ruleCount":-1,"#),
        (#""ruleCount":2,"#, #""ruleCount":1000000,"#),
        (#""checkedAt":"2027-01-15T08:01:00Z""#, #""checkedAt":"2027-01-15T07:59:59Z""#),
        (#""ruleCount":2,"#, #""ruleCount":2,"host":"ads.example","#),
        (#""schema":"wardaxis.safari-rules-status""#, #""schema":"wardaxis.security-policy""#),
        (#""schemaVersion":1"#, #""schemaVersion":2"#)
    ])
    func `A report that contradicts itself or its schema is unreadable`(original: String, replacement: String) async throws {
        let container = try TemporaryAppGroupContainer()
        try store(Self.serving, in: container)
        let stored = try #require(String(data: Data(contentsOf: container.statusFile), encoding: .utf8))
        let edited = stored.replacingOccurrences(of: original, with: replacement)
        try #require(edited != stored)

        try plant(Data(edited.utf8), in: container)

        #expect(await read(container) == .unreadable)
    }

    // MARK: - Size bound

    @Test
    func `A valid report is read at the size bound and refused one byte over it`() async throws {
        let container = try TemporaryAppGroupContainer()
        try store(Self.serving, in: container)
        let stored = try Data(contentsOf: container.statusFile)
        // Trailing whitespace keeps the document valid, so only the size can refuse it.
        let atBound = stored + Data(repeating: 0x20, count: Self.maximumReportSize - stored.count)

        try plant(atBound, in: container)
        #expect(await read(container) == .reported(Self.serving))
        try plant(atBound + Data([0x20]), in: container)
        #expect(await read(container) == .unreadable)
    }

    // MARK: - Planted paths

    @Test
    func `A symbolic link to a valid report is not followed`() async throws {
        let container = try TemporaryAppGroupContainer()
        try store(Self.serving, in: container)
        let target = container.url.appending(path: "target.json")
        try FileManager.default.moveItem(at: container.statusFile, to: target)
        try FileManager.default.createSymbolicLink(at: container.statusFile, withDestinationURL: target)

        #expect(await read(container) == .unreadable)
    }

    @Test
    func `A dangling link is unreadable, never no report`() async throws {
        let container = try TemporaryAppGroupContainer()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: container.statusFile, withDestinationURL: container.url.appending(path: "missing"))

        #expect(await read(container) == .unreadable)
    }

    @Test
    func `A directory at the path is unreadable`() async throws {
        let container = try TemporaryAppGroupContainer()
        try FileManager.default.createDirectory(at: container.statusFile, withIntermediateDirectories: true)

        #expect(await read(container) == .unreadable)
    }

    @Test(.timeLimit(.minutes(1)))
    func `A FIFO at the path neither hangs the read nor passes as no report`() async throws {
        let container = try TemporaryAppGroupContainer()
        try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
        #expect(mkfifo(container.statusFile.path(percentEncoded: false), 0o600) == 0)

        #expect(await read(container) == .unreadable)
    }

    @Test(.enabled(if: getuid() != 0))
    func `A report that may not be opened is unreadable, never no report`() async throws {
        let container = try TemporaryAppGroupContainer()
        try store(Self.serving, in: container)
        let path = container.statusFile.path(percentEncoded: false)
        #expect(chmod(path, 0o000) == 0)
        defer { _ = chmod(path, 0o600) }

        #expect(await read(container) == .unreadable)
    }

    // MARK: - Read only

    enum Planted: CaseIterable {
        case nothing
        case validWithAWiderMode
        case damaged
        case oversize
        case link
    }

    /// Every item below the container, a link as itself.
    private func snapshot(of container: TemporaryAppGroupContainer) throws -> [String] {
        let root = container.url.path(percentEncoded: false)
        return try FileManager.default.subpathsOfDirectory(atPath: root).sorted().map { name in
            let path = container.url.appending(path: name).path(percentEncoded: false)
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            let type = try #require(attributes[.type] as? FileAttributeType)
            let mode = try #require(attributes[.posixPermissions] as? Int)
            let modified = try #require(attributes[.modificationDate] as? Date)
            let content = switch type {
            case .typeRegular: try Data(contentsOf: URL(filePath: path)).base64EncodedString()
            case .typeSymbolicLink: try FileManager.default.destinationOfSymbolicLink(atPath: path)
            default: ""
            }
            return "\(name) \(type.rawValue) \(mode) \(modified.timeIntervalSince1970) \(content)"
        }
    }

    @Test(arguments: Planted.allCases)
    func `A read changes nothing on disk`(planted: Planted) async throws {
        let container = try TemporaryAppGroupContainer()
        switch planted {
        case .nothing:
            break
        case .validWithAWiderMode:
            try store(Self.serving, in: container)
            try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: container.statusFile.path(percentEncoded: false))
        case .damaged:
            try plant(Data("damaged".utf8), in: container)
        case .oversize:
            try plant(Data(repeating: 0x20, count: Self.maximumReportSize + 1), in: container)
        case .link:
            try FileManager.default.createDirectory(at: container.directory, withIntermediateDirectories: true)
            let target = container.url.appending(path: "target.json")
            try Data("kept".utf8).write(to: target)
            try FileManager.default.createSymbolicLink(at: container.statusFile, withDestinationURL: target)
        }
        let before = try snapshot(of: container)

        _ = await read(container)

        #expect(try snapshot(of: container) == before)
    }

    // MARK: - Container

    @Test
    func `Without a container the report is unreadable, never no report`() async {
        #expect(await SafariRulesStatusService(containerURL: nil).read() == .unreadable)
    }

    @Test(arguments: [nil, "", "$(APP_GROUP_ID)"] as [String?])
    func `A host that names no usable App Group reads as unreadable`(identifier: String?) async throws {
        var info: [String: Any] = ["CFBundleIdentifier": "com.example.host"]
        if let identifier {
            info[URLFilterPolicyLocation.appGroupInfoKey] = identifier
        }
        let host = try TemporaryBundle(info: info)

        #expect(await SafariRulesStatusService.appGroup(in: host.bundle).read() == .unreadable)
    }

    @Test
    func `A container that is a plain file is unreadable`() async throws {
        let container = try TemporaryAppGroupContainer()
        let blocker = container.url.appending(path: "not-a-directory")
        try Data().write(to: blocker)

        #expect(await SafariRulesStatusService(containerURL: blocker).read() == .unreadable)
    }

    @Test
    func `The container is resolved at each read, never when the service is built`() async throws {
        let container = try TemporaryAppGroupContainer()
        let resolutions = ResolutionCount()
        let root = container.url
        let service = SafariRulesStatusService { resolutions.next(root) }

        #expect(resolutions.value == 0)
        _ = await service.read()
        #expect(resolutions.value == 1)
        _ = await service.read()
        #expect(resolutions.value == 2)
    }
#endif

    // MARK: - Extension state

    @Test(arguments: [true, false, nil] as [Bool?])
    func `The extension state is the answer of the system`(answer: Bool?) async {
        let service = SafariRulesStatusService(resolveContainer: { nil }, queryExtension: { answer })

        #expect(await service.isExtensionEnabled() == answer)
    }

    @Test
    func `A query that fails is unknown, never off`() async {
        let service = SafariRulesStatusService(resolveContainer: { nil }, queryExtension: { throw CocoaError(.featureUnsupported) })

        #expect(await service.isExtensionEnabled() == nil)
    }

    @Test(arguments: [nil, "", "com.evil.safari", "$(SAFARI_EXTENSION_BUNDLE_ID)"] as [String?])
    func `A host that names no extension of its own gets no state`(identifier: String?) async throws {
        var info: [String: Any] = ["CFBundleIdentifier": "com.example.host"]
        if let identifier {
            info[SafariRulesNotifier.extensionInfoKey] = identifier
        }
        let host = try TemporaryBundle(info: info)

        #expect(await SafariRulesStatusService.appGroup(in: host.bundle).isExtensionEnabled() == nil)
    }
}
