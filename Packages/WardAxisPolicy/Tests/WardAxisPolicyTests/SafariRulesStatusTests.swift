//
//  SafariRulesStatusTests.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private typealias Status = SafariRulesStatus
private typealias Refusal = URLFilterPolicyReader.Refusal

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func status(_ reply: SafariRulesReply, after previous: Status? = nil, at offset: TimeInterval = 0) -> Status {
    Status(reply: reply, previous: previous, now: start + offset)
}

private func rules(_ policy: SecurityPolicy = denyAds, _ source: SafariRulesReply.Source = .document(isNew: false, fault: nil)) throws -> SafariRulesReply {
    try .rules(compiled(policy), source)
}

private func serving(
    revision: Int64? = 2,
    ruleCount: Int? = 2,
    issue: Status.Issue? = nil,
    installation: Status.Installation? = .pending,
    since: TimeInterval = 0,
    checkedAt: TimeInterval = 0
) -> Status {
    Status(
        state: .serving,
        revision: revision,
        ruleCount: ruleCount,
        issue: issue,
        installation: installation,
        since: start + since,
        checkedAt: start + checkedAt
    )
}

private func kept(_ issue: Status.Issue?, since: TimeInterval = 0, checkedAt: TimeInterval = 0) -> Status {
    Status(state: .kept, issue: issue, since: start + since, checkedAt: start + checkedAt)
}

private func roundTrip(_ status: Status) throws -> Status {
    try SchemaCodec.decode(Status.self, from: SchemaCodec.encode(status))
}

/// Every refusal and the issue it is reported as.
private let refusalIssues: [(Refusal, Status.Issue)] = [
    (.tooManyKeywords, .overflow),
    (.acceptedRecordUnreadable, .recordFault),
    (.acceptedRecordNotStored, .recordFault),
    (.acceptedRecordUnavailable, .recordFault),
    (.noContainer, .policyRefused),
    (.unreadable, .policyRefused),
    (.tooLarge, .policyRefused),
    (.invalid(.malformed), .policyRefused),
    (.staleRevision, .policyRefused),
    (.conflictingRevision, .policyRefused),
    (.missingAfterAccepted, .policyRefused),
    (.noUsablePolicy, .policyRefused)
]

@Suite("Safari rules status")
struct SafariRulesStatusTests {
    private func reply(_ policy: SecurityPolicy, in workspace: Workspace) -> SafariRulesReply {
        SafariRulesReply(.accepted(policy), isWithdrawn: false, recordURL: workspace.record)
    }

    // MARK: - From a reply

    @Test
    func `A served document reports its revision and rule count, pending installation`() throws {
        let result = try status(rules(denyAds, .document(isNew: true, fault: nil)))

        #expect(result == serving())
        #expect(result.servedPolicy == .revision(2))
        #expect(try roundTrip(result) == result)
    }

    @Test(arguments: refusalIssues)
    func `A served accepted copy names why the document was refused`(_ refusal: URLFilterPolicyReader.Refusal, _ issue: SafariRulesStatus.Issue) throws {
        let result = try status(rules(denyAds, .acceptedCopy(refusal)))

        #expect(result == serving(issue: issue))
        #expect(try roundTrip(result) == result)
    }

    @Test(arguments: [Refusal.acceptedRecordUnreadable, .acceptedRecordNotStored])
    func `A served document with a record fault reports it`(_ fault: URLFilterPolicyReader.Refusal) throws {
        let result = try status(rules(denyAds, .document(isNew: true, fault: fault)))

        #expect(result == serving(issue: .recordFault))
        #expect(try roundTrip(result) == result)
    }

    @Test(arguments: refusalIssues)
    func `A refusal with nothing to serve keeps the rules and names the issue`(_ refusal: URLFilterPolicyReader.Refusal, _ issue: SafariRulesStatus.Issue) throws {
        let result = status(.unchanged(.refused(refusal)))

        #expect(result == kept(issue))
        #expect(result.servedPolicy == nil)
        #expect(try roundTrip(result) == result)
    }

    @Test(arguments: [
        (SafariRulesReply.Reason.noPolicyFile, Status.State.noPolicy, Status.Issue?.none),
        (.noPrivateDirectory, .kept, .recordFault),
        (.tooManyRules, .kept, .overflow)
    ])
    func `An unchanged reply reports its state and issue`(_ reason: SafariRulesReply.Reason, _ state: SafariRulesStatus.State, _ issue: SafariRulesStatus.Issue?) throws {
        let result = status(.unchanged(reason))

        #expect(result == Status(state: state, issue: issue, since: start, checkedAt: start))
        #expect(result.servedPolicy == nil)
        #expect(try roundTrip(result) == result)
    }

    @Test
    func `A withdrawal is pending installation with no revision or count`() throws {
        let result = status(.withdrawn)

        #expect(result == Status(state: .withdrawn, installation: .pending, since: start, checkedAt: start))
        #expect(result.servedPolicy == .withdrawn)
        #expect(try roundTrip(result) == result)
    }

    @Test
    func `A policy over the limit with no accepted one is an overflow`() throws {
        let result = try status(reply(denying(hostCount: 30_001), in: Workspace()))

        #expect(result == kept(.overflow))
        #expect(try roundTrip(result) == result)
    }

    @Test
    func `An overflow after an accept names the revision that stays, and repeats are one event`() throws {
        let workspace = try Workspace()
        let served = status(reply(denyAds, in: workspace))
        let over = reply(denying(hostCount: 30_001), in: workspace)

        let first = status(over, after: served, at: 60)
        let second = status(over, after: first, at: 120)

        #expect(served.issue == nil)
        #expect(first == serving(issue: .overflow, since: 60, checkedAt: 60))
        #expect(second == serving(issue: .overflow, since: 60, checkedAt: 120))
    }

    @Test
    func `An overflow with a higher revision leaves the accepted record file unchanged`() throws {
        let workspace = try Workspace()
        _ = reply(denyAds, in: workspace)
        let bytes = try Data(contentsOf: workspace.record)
        let number = try fileNumber(of: workspace.record)

        let result = status(reply(testPolicy(revision: 9, denying(hostCount: 30_001).rules), in: workspace))

        #expect(result == serving(issue: .overflow))
        #expect(try Data(contentsOf: workspace.record) == bytes)
        #expect(try fileNumber(of: workspace.record) == number)
    }

    @Test(arguments: [#"{"revision":7,"tag":"v1-0000000000000000-1"}"#, "damaged"])
    func `An overflow is reported when the record holds no policy to serve`(_ record: String) throws {
        let workspace = try Workspace()
        try FileManager.default.createDirectory(at: workspace.record.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(record.utf8).write(to: workspace.record)

        #expect(status(reply(denying(hostCount: 30_001), in: workspace)) == kept(.overflow))
        #expect(try Data(contentsOf: workspace.record) == Data(record.utf8))
    }

    /// Otherwise a policy over Safari's limit would be recorded as accepted before its rules are refused.
    @Test
    func `The accepted policy never needs more rules than Safari takes`() {
        #expect(URLFilterPrefilter.maximumKeywordCount <= SafariBlockingRules.maximumRuleCount)
    }

    // MARK: - Installation

    @Test(arguments: [Status.Installation.installed, .failed])
    func `A repeat of the same policy keeps its installation, also when only the issue changes`(_ installation: SafariRulesStatus.Installation) throws {
        let first = try #require(status(rules()).recording(installation, of: .revision(2)))

        let repeated = try status(rules(), after: first, at: 60)
        let refused = try status(rules(denyAds, .acceptedCopy(.unreadable)), after: repeated, at: 120)

        #expect(repeated == serving(installation: installation, checkedAt: 60))
        #expect(refused == serving(issue: .policyRefused, installation: installation, since: 120, checkedAt: 120))
    }

    @Test(arguments: [
        denying("other.example", revision: 3),
        testPolicy(revision: 3, denyAds.rules),
        denying("one.example", revision: 2)
    ])
    func `Another revision or rule count is pending again and keeps when the state began`(_ next: SecurityPolicy) throws {
        let installed = try #require(status(rules()).recording(.installed, of: .revision(2)))

        let result = try status(rules(next), after: installed, at: 60)

        #expect(try result == serving(revision: next.revision, ruleCount: compiled(next).rules.count, checkedAt: 60))
    }

    @Test
    func `A withdrawal and the policy after it are each pending again`() throws {
        let installed = try #require(status(rules()).recording(.installed, of: .revision(2)))

        let withdrawn = status(.withdrawn, after: installed, at: 60)
        let cleared = try #require(withdrawn.recording(.installed, of: .withdrawn))
        let repeated = status(.withdrawn, after: cleared, at: 120)
        let again = try status(rules(), after: repeated, at: 180)

        #expect(withdrawn.installation == .pending)
        #expect(withdrawn.since == start + 60)
        #expect(repeated == Status(state: .withdrawn, installation: .installed, since: start + 60, checkedAt: start + 120))
        #expect(again == serving(since: 180, checkedAt: 180))
    }

    // MARK: - Since

    @Test
    func `Since stays over repeats and resets when the issue changes`() {
        let first = status(.unchanged(.refused(.unreadable)))
        let second = status(.unchanged(.refused(.tooLarge)), after: first, at: 60)
        let third = status(.unchanged(.noPrivateDirectory), after: second, at: 120)

        #expect(second == kept(.policyRefused, checkedAt: 60))
        #expect(third == kept(.recordFault, since: 120, checkedAt: 120))
    }

    @Test
    func `Since resets when the state changes under the same issue`() throws {
        let over = status(.unchanged(.tooManyRules))

        let result = try status(rules(denyAds, .acceptedCopy(.tooManyKeywords)), after: over, at: 60)

        #expect(result == serving(issue: .overflow, since: 60, checkedAt: 60))
    }

    @Test
    func `A clock set back never leaves since after the check time`() throws {
        let first = status(.unchanged(.tooManyRules), at: 3600)

        let earlier = status(.unchanged(.tooManyRules), after: first)

        #expect(earlier == kept(.overflow))
        #expect(try roundTrip(earlier) == earlier)
    }

    @Test
    func `Dates are rounded down to whole seconds`() throws {
        let result = status(.unchanged(.tooManyRules), at: 0.9)

        #expect(result == kept(.overflow))
        #expect(try roundTrip(result) == result)
    }

    // MARK: - Install report

    @Test(arguments: [Status.Installation.pending, .installed, .failed])
    func `A report of the served policy changes only the installation`(_ installation: SafariRulesStatus.Installation) {
        let current = serving(issue: .recordFault, checkedAt: 60)
        let withdrawn = status(.withdrawn)

        #expect(current.recording(installation, of: .revision(2)) == serving(issue: .recordFault, installation: installation, checkedAt: 60))
        #expect(withdrawn.recording(installation, of: .withdrawn) == Status(state: .withdrawn, installation: installation, since: start, checkedAt: start))
    }

    @Test
    func `A late report of another policy is dropped`() {
        let current = serving()

        #expect(current.recording(.installed, of: .revision(1)) == nil)
        #expect(current.recording(.installed, of: .revision(3)) == nil)
        #expect(current.recording(.installed, of: .withdrawn) == nil)
        #expect(status(.withdrawn).recording(.installed, of: .revision(2)) == nil)
    }

    @Test(arguments: [SafariServedPolicy.revision(2), .withdrawn])
    func `A state that serves nothing takes no report`(_ policy: SafariServedPolicy) {
        #expect(status(.unchanged(.noPolicyFile)).recording(.installed, of: policy) == nil)
        #expect(kept(.overflow).recording(.failed, of: policy) == nil)
    }

    // MARK: - Validation

    @Test(arguments: [
        (serving(revision: nil), "revision", SchemaViolation.Reason.missingRequired),
        (serving(revision: 0), "revision", .outOfRange),
        (serving(revision: -1), "revision", .outOfRange),
        (serving(ruleCount: nil), "ruleCount", .missingRequired),
        (serving(ruleCount: -1), "ruleCount", .contradictory),
        (serving(ruleCount: SafariBlockingRules.maximumRuleCount + 1), "ruleCount", .contradictory),
        (serving(installation: nil), "installation", .missingRequired),
        (serving(since: 1), "since", .contradictory),
        (Status(state: .withdrawn, revision: 2, installation: .pending, since: start, checkedAt: start), "revision", .contradictory),
        (Status(state: .withdrawn, ruleCount: 0, installation: .pending, since: start, checkedAt: start), "ruleCount", .contradictory),
        (Status(state: .withdrawn, issue: .overflow, installation: .pending, since: start, checkedAt: start), "issue", .contradictory),
        (Status(state: .noPolicy, ruleCount: 0, since: start, checkedAt: start), "ruleCount", .contradictory),
        (Status(state: .noPolicy, installation: .pending, since: start, checkedAt: start), "installation", .contradictory),
        (Status(state: .kept, revision: 2, issue: .overflow, since: start, checkedAt: start), "revision", .contradictory),
        (Status(state: .kept, ruleCount: 0, issue: .overflow, since: start, checkedAt: start), "ruleCount", .contradictory),
        (Status(state: .kept, issue: .overflow, installation: .failed, since: start, checkedAt: start), "installation", .contradictory),
        (kept(.overflow, since: 1), "since", .contradictory)
    ])
    func `A combination the extension never writes is refused at its field`(_ status: SafariRulesStatus, _ field: String, _ reason: SchemaViolation.Reason) {
        let violation = SchemaViolation(path: "$.body.\(field)", reason: reason)

        #expect(throws: violation) {
            try status.validate()
        }
        #expect(throws: SchemaError.invalid(violation)) {
            try SchemaCodec.encode(status)
        }
    }

    @Test(arguments: [
        serving(revision: 1, ruleCount: 0),
        serving(revision: .max, ruleCount: SafariBlockingRules.maximumRuleCount, issue: .overflow, installation: .failed)
    ])
    func `The bounds themselves are accepted`(_ status: SafariRulesStatus) throws {
        #expect(try roundTrip(status) == status)
    }

    private static let time = "2026-12-23T10:00:00Z"

    private func document(_ fields: String, schema: String = "wardaxis.safari-rules-status", version: Int = 1) -> Data {
        let body = #"{\#(fields),"since":"\#(Self.time)","checkedAt":"\#(Self.time)"}"#
        return Data(#"{"schema":"\#(schema)","schemaVersion":\#(version),"body":\#(body)}"#.utf8)
    }

    @Test(arguments: [
        #""state":"serving","installation":"pending""#,
        #""state":"withdrawn""#,
        #""state":"kept""#,
        #""state":"noPolicy","issue":"overflow""#,
        #""state":"noPolicy","revision":3"#
    ])
    func `A contradictory report is refused`(_ fields: String) {
        #expect {
            try SchemaCodec.decode(Status.self, from: document(fields))
        } throws: { error in
            if case .invalid = error as? SchemaError { true } else { false }
        }
    }

    @Test
    func `A field the schema does not define is refused`() {
        #expect(throws: SchemaError.unknownField(path: "$.body")) {
            try SchemaCodec.decode(Status.self, from: document(#""state":"noPolicy","host":"ads.example""#))
        }
    }

    @Test
    func `Another schema version or kind is refused`() {
        #expect(throws: SchemaError.unsupportedVersion(2, supported: SchemaVersion.onlyV1)) {
            try SchemaCodec.decode(Status.self, from: document(#""state":"noPolicy""#, version: 2))
        }
        #expect(throws: SchemaError.wrongKind(expected: .safariRulesStatus)) {
            try SchemaCodec.decode(Status.self, from: document(#""state":"noPolicy""#, schema: "wardaxis.security-policy"))
        }
    }

    @Test(arguments: [
        #""state":"blocking""#,
        #""state":"kept","issue":"other""#,
        #""state":"withdrawn","installation":"done""#
    ])
    func `A value outside its closed set is refused`(_ fields: String) {
        #expect {
            try SchemaCodec.decode(Status.self, from: document(fields))
        } throws: { error in
            if case .wrongShape = error as? SchemaError { true } else { false }
        }
    }

    @Test
    func `A plain JSON decoder cannot skip the checks`() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Status.self, from: Data(#"{"state":"noPolicy","since":0,"checkedAt":0}"#.utf8))
        }
    }

    // MARK: - No host

    @Test
    func `The encoded status holds no host of the policy or of a refused document`() throws {
        let host = "secret-host.example"
        let statuses = try [
            status(rules(denying(host, revision: 2))),
            status(rules(denying(host, revision: 2), .acceptedCopy(.invalid(.unknownField(path: "$.body.\(host)"))))),
            status(.unchanged(.refused(.invalid(.wrongShape(path: "$.body.\(host)")))))
        ]

        for status in statuses {
            let text = try String(decoding: SchemaCodec.encode(status), as: UTF8.self)
            #expect(!text.contains("secret-host"))
        }
    }
}

@Suite("Safari rules status file")
struct SafariRulesStatusFileTests {
    private func file(in workspace: Workspace) -> URL {
        workspace.directory.appendingPathComponent("Status", isDirectory: true).appendingPathComponent("status.json", isDirectory: false)
    }

    private func store(_ status: Status, at url: URL) throws {
        try Status.update(at: url) { _ in status }
    }

    private func makeDirectory(for url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    @Test
    func `No file is absent`() throws {
        let workspace = try Workspace()

        #expect(Status.load(from: file(in: workspace)) == .absent)
    }

    @Test
    func `The first write creates an owner only directory and file`() throws {
        let workspace = try Workspace()
        let url = file(in: workspace)
        var seen: [Status?] = []

        try Status.update(at: url) {
            seen.append($0)
            return serving()
        }

        #expect(seen == [nil])
        #expect(Status.load(from: url) == .status(serving()))
        #expect(try posixPermissions(of: url) == PrivateFileMode.file)
        #expect(try posixPermissions(of: url.deletingLastPathComponent()) == PrivateFileMode.directory)
    }

    @Test
    func `A directory with a wider mode is made owner only`() throws {
        let workspace = try Workspace()
        let url = file(in: workspace)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])

        try store(serving(), at: url)

        #expect(try posixPermissions(of: url.deletingLastPathComponent()) == PrivateFileMode.directory)
    }

    @Test(arguments: [
        (0.0, false),
        (1, false),
        (Status.refreshInterval - 1, false),
        (Status.refreshInterval, true),
        (Status.refreshInterval * 6, true),
        // The stored check time is in the future of this one.
        (-1, true)
    ])
    func `An unchanged status is written again only past the refresh interval or with a stored time ahead`(_ offset: TimeInterval, _ isWritten: Bool) throws {
        let workspace = try Workspace()
        let url = file(in: workspace)
        try store(kept(.overflow), at: url)
        let number = try fileNumber(of: url)
        let next = kept(.overflow, since: min(offset, 0), checkedAt: offset)

        try store(next, at: url)

        #expect(try (fileNumber(of: url) != number) == isWritten)
        #expect(Status.load(from: url) == .status(isWritten ? next : kept(.overflow)))
    }

    @Test(arguments: [
        serving(revision: 3),
        serving(ruleCount: 1),
        serving(issue: .recordFault),
        serving(installation: .installed),
        kept(.overflow)
    ])
    func `A change is written at once`(_ next: SafariRulesStatus) throws {
        let workspace = try Workspace()
        let url = file(in: workspace)
        try store(serving(), at: url)
        var seen: [Status?] = []

        try Status.update(at: url) {
            seen.append($0)
            return next
        }

        #expect(seen == [serving()])
        #expect(Status.load(from: url) == .status(next))
    }

    @Test
    func `A change that gives nothing writes nothing`() throws {
        let workspace = try Workspace()
        let url = file(in: workspace)

        try Status.update(at: url) { _ in nil }
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))

        try store(serving(), at: url)
        let number = try fileNumber(of: url)
        try Status.update(at: url) { $0?.recording(.installed, of: .revision(1)) }
        #expect(try fileNumber(of: url) == number)
        #expect(Status.load(from: url) == .status(serving()))
    }

    @Test
    func `A status that fails validation is not written`() throws {
        let workspace = try Workspace()
        let url = file(in: workspace)

        #expect(throws: SchemaError.self) {
            try store(kept(nil), at: url)
        }
        #expect(Status.load(from: url) == .absent)
    }

    @Test
    func `A valid report over the size bound is unreadable, and one at the bound loads`() throws {
        let workspace = try Workspace()
        let valid = try SchemaCodec.encode(serving())
        let padding = Data(repeating: UInt8(ascii: " "), count: Status.maximumFileSize - valid.count)

        let atBound = try workspace.write(valid + padding, as: "at-bound.json")
        let over = try workspace.write(valid + padding + Data(" ".utf8), as: "over.json")

        #expect(Status.load(from: atBound) == .status(serving()))
        #expect(Status.load(from: over) == .unreadable)
    }

    /// What a group member can put at the status path.
    enum Planted: CaseIterable, Sendable {
        case damaged
        case empty
        case oversize
        case linkToValidStatus
        case danglingLink
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        case fifo
#endif
    }

    @Test(.timeLimit(.minutes(1)), arguments: Planted.allCases)
    func `A planted item is unreadable and replaced, and a link target is not touched`(_ planted: Planted) throws {
        let workspace = try Workspace()
        let url = file(in: workspace)
        try makeDirectory(for: url)
        let target = workspace.directory.appendingPathComponent("target.json")
        let targetBytes = try SchemaCodec.encode(kept(.recordFault))
        switch planted {
        case .damaged:
            try Data("not a report".utf8).write(to: url)
        case .empty:
            try Data().write(to: url)
        case .oversize:
            try Data(repeating: UInt8(ascii: " "), count: Status.maximumFileSize + 1).write(to: url)
        case .linkToValidStatus:
            try targetBytes.write(to: target)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        case .danglingLink:
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        case .fifo:
            #expect(mkfifo(url.path, 0o600) == 0)
#endif
        }
        #expect(Status.load(from: url) == .unreadable)
        var seen: [Status?] = []

        try Status.update(at: url) {
            seen.append($0)
            return serving()
        }

        #expect(seen == [nil])
        #expect(Status.load(from: url) == .status(serving()))
        #expect((try? Data(contentsOf: target)) == (planted == .linkToValidStatus ? targetBytes : nil))
    }

    @Test
    func `An empty directory at the path is unreadable, and the next status replaces it`() throws {
        let workspace = try Workspace()
        let url = file(in: workspace)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        #expect(Status.load(from: url) == .unreadable)
        try store(serving(), at: url)
        #expect(Status.load(from: url) == .status(serving()))
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["status.json"])
    }

    @Test
    func `A planted directory tree is never walked, and the write fails`() throws {
        let workspace = try Workspace()
        let url = file(in: workspace)
        let nested = url.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        #expect(throws: (any Error).self) {
            try store(serving(), at: url)
        }
        #expect(FileManager.default.fileExists(atPath: nested.path(percentEncoded: false)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["status.json"])
    }

    @Test
    func `An update says whether it wrote`() throws {
        let workspace = try Workspace()
        let url = file(in: workspace)

        #expect(try Status.update(at: url) { _ in serving() })
        #expect(try !Status.update(at: url) { _ in serving() })
        #expect(try !Status.update(at: url) { _ in nil })
    }
}
