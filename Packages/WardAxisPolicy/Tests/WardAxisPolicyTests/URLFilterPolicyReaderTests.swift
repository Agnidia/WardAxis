//
//  URLFilterPolicyReaderTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private func isInvalid(_ outcome: URLFilterPolicyReader.Outcome) -> Bool {
    if case .refused(.invalid) = outcome {
        true
    } else {
        false
    }
}

@Suite("URL filter policy reader")
struct URLFilterPolicyReaderTests {
    // MARK: - Location
    
    @Test
    func `The file sits in the URLFilter directory of the container`() {
        let container = URL(fileURLWithPath: "/containers/group", isDirectory: true)
        
        #expect(URLFilterPolicyLocation.fileURL(inContainer: container).path == "/containers/group/URLFilter/policy.json")
    }
    
    @Test
    func `The withdrawal marker sits next to the policy file`() {
        let container = URL(fileURLWithPath: "/containers/group", isDirectory: true)
        
        #expect(URLFilterPolicyLocation.withdrawalURL(inContainer: container).path == "/containers/group/URLFilter/withdrawn")
    }
    
    /// What a group member can put at the marker's path.
    enum Marker: CaseIterable, Sendable {
        case emptyFile
        case missing
        case nonEmptyFile
        case linkToEmptyFile
        case danglingLink
        case directory
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        case fifo
#endif
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: Marker.allCases)
    func `Only an empty regular file is a withdrawal`(_ marker: Marker) throws {
        let workspace = try Workspace()
        let url = workspace.directory.appendingPathComponent("withdrawn")
        switch marker {
        case .emptyFile:
            try workspace.write(Data(), as: "withdrawn")
        case .missing:
            break
        case .nonEmptyFile:
            try workspace.write(Data([0]), as: "withdrawn")
        case .linkToEmptyFile:
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: workspace.write(Data(), as: "target"))
        case .danglingLink:
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: workspace.missing)
        case .directory:
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        case .fifo:
            #expect(mkfifo(url.path, 0o600) == 0)
#endif
        }
        
        #expect(URLFilterPolicyLocation.isWithdrawn(at: url) == (marker == .emptyFile))
    }
    
    @Test
    func `The App Group identifier is the Info.plist value`() {
        #expect(URLFilterPolicyLocation.appGroupIdentifier(fromInfoValue: "group.com.example.host") == "group.com.example.host")
    }
    
    @Test
    func `No value, an empty, an unexpanded and a non-string one name no App Group`() {
        let unusable: [Any?] = [nil, "", "$(APP_GROUP_ID)", 7, ["group.com.example.host"]]
        
        for value in unusable {
            #expect(URLFilterPolicyLocation.appGroupIdentifier(fromInfoValue: value) == nil, "\(String(describing: value))")
        }
    }

#if canImport(Darwin)
    @Test
    func `A bundle with no App Group is refused, not read as an absent file`() {
        // The test runner's bundle names no App Group.
        #expect(URLFilterPolicyReader.readAppGroup(of: .main) == .refused(.noContainer))
    }
#endif

    // MARK: - Reading
    
    @Test
    func `No file is absent`() throws {
        let workspace = try Workspace()
        
        #expect(URLFilterPolicyReader.read(at: workspace.missing) == .absent)
    }
    
    @Test
    func `A valid document is accepted as the typed policy`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(SchemaCodec.encode(denyAds))
        
        #expect(URLFilterPolicyReader.read(at: url) == .accepted(denyAds))
    }
    
    @Test
    func `A fixture document is accepted`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(Fixture.data("policy.v1"))
        
        guard case .accepted(let policy) = URLFilterPolicyReader.read(at: url) else {
            Issue.record("the fixture was refused")
            return
        }
        #expect(policy.identifier == "office-network")
    }
    
    @Test
    func `A file over the bound is refused by its attributes, before any read`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(ProviderPolicyDocument.oversizeBytes)
        
        #expect(URLFilterPolicyReader.read(at: url) == .refused(.tooLarge))
    }
    
    @Test
    func `A file of exactly the bound is read, then judged by the decoder`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(Data(repeating: UInt8(ascii: "{"), count: SchemaLimits.maximumDocumentSize))
        
        #expect(isInvalid(URLFilterPolicyReader.read(at: url)))
    }
    
    @Test
    func `An empty file is refused by the decoder`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(Data())
        
        #expect(isInvalid(URLFilterPolicyReader.read(at: url)))
    }
    
    @Test(arguments: ["not json", "{\"schema\":", "[]", "{\"schema\": \"wardaxis.security-policy\"}", "{\u{0}}"])
    func `Malformed JSON is refused`(_ text: String) throws {
        let workspace = try Workspace()
        let url = try workspace.write(Data(text.utf8))
        
        #expect(isInvalid(URLFilterPolicyReader.read(at: url)))
    }
    
    @Test
    func `A schema version this build does not know is refused`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(Fixture.data("policy-unknown-version"))
        
        #expect(URLFilterPolicyReader.read(at: url) == .refused(.invalid(.unsupportedVersion(2, supported: SchemaVersion.onlyV1))))
    }
    
    @Test
    func `A document of another kind is refused`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(Fixture.data("policy-wrong-kind"))
        
        #expect(URLFilterPolicyReader.read(at: url) == .refused(.invalid(.wrongKind(expected: .securityPolicy))))
    }
    
    @Test
    func `A policy that fails validation is refused`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(Fixture.data("policy-uppercase-host"))
        
        #expect(URLFilterPolicyReader.read(at: url) == .refused(.invalid(.invalid(SchemaViolation(
            path: "$.body.rules[0].match.destinationHosts[1]",
            reason: .malformedHost
        )))))
    }
    
    @Test
    func `A document that repeats a key is refused`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(Fixture.data("policy-duplicate-key"))
        
        #expect(URLFilterPolicyReader.read(at: url) == .refused(.invalid(.duplicateField)))
    }
    
    @Test
    func `A directory in place of the file is unreadable`() throws {
        let workspace = try Workspace()
        let url = workspace.directory.appendingPathComponent("policy.json", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        
        #expect(URLFilterPolicyReader.read(at: url) == .refused(.unreadable))
    }
    
    @Test
    func `A symbolic link is unreadable, so the path cannot be pointed elsewhere`() throws {
        let workspace = try Workspace()
        let target = try workspace.write(SchemaCodec.encode(denyAds), as: "target.json")
        let link = workspace.directory.appendingPathComponent("policy.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        
        #expect(URLFilterPolicyReader.read(at: link) == .refused(.unreadable))
    }
    
    @Test
    func `A dangling symbolic link is unreadable, not absent`() throws {
        let workspace = try Workspace()
        let link = workspace.directory.appendingPathComponent("policy.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: workspace.missing)
        
        #expect(URLFilterPolicyReader.read(at: link) == .refused(.unreadable))
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test
    func `A FIFO is unreadable and the read does not block`() throws {
        let workspace = try Workspace()
        let fifo = workspace.directory.appendingPathComponent("policy.json")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        
        #expect(URLFilterPolicyReader.read(at: fifo) == .refused(.unreadable))
    }
#endif

    @Test
    func `A path whose parent is a file is unreadable, not absent`() throws {
        let workspace = try Workspace()
        let parent = try workspace.write(Data("x".utf8), as: "parent")
        
        #expect(URLFilterPolicyReader.read(at: parent.appendingPathComponent("policy.json")) == .refused(.unreadable))
    }
    
    @Test
    func `The refusal reasons are fixed text or schema paths`() {
        typealias Refusal = URLFilterPolicyReader.Refusal
        #expect(Refusal.unreadable.logDescription == "policy file unreadable")
        #expect(Refusal.tooLarge.logDescription == "policy file too large")
        #expect(Refusal.tooManyKeywords.logDescription == "policy has too many keywords")
        #expect(Refusal.invalid(.duplicateField).logDescription == "policy refused: duplicateField")
        #expect(Refusal.staleRevision.logDescription == "policy revision is older than the accepted one")
        #expect(Refusal.conflictingRevision.logDescription == "policy revision equals the accepted one with other content")
        #expect(Refusal.missingAfterAccepted.logDescription == "policy file missing after a policy was accepted")
        #expect(Refusal.acceptedRecordUnreadable.logDescription == "accepted policy record unreadable")
    }
    
    @Test
    func `A path the document supplied never reaches the log`() {
        let secret = "attacker-chosen-key"
        
        for error in [SchemaError.unknownField(path: "$.body.\(secret)"), .wrongShape(path: "$.body.\(secret)")] {
            let text = URLFilterPolicyReader.Refusal.invalid(error).logDescription
            #expect(!text.contains(secret))
            #expect(text.hasPrefix("policy refused: "))
        }
        #expect(URLFilterPolicyReader.Refusal.invalid(.unknownField(path: "$.x")).logDescription == "policy refused: unknownField")
        #expect(URLFilterPolicyReader.Refusal.invalid(.wrongShape(path: "$.x")).logDescription == "policy refused: wrongShape")
    }
    
    // MARK: - Decision
    
    private func decide(
        _ outcome: URLFilterPolicyReader.Outcome,
        accepted: URLFilterAcceptedPolicy.Loaded = .none,
        existingTag: String? = nil,
        recordStorable: Bool = true
    ) throws -> URLFilterPolicyReader.Decision {
        try URLFilterPolicyReader.decide(for: outcome, accepted: accepted, existingTag: existingTag, recordStorable: recordStorable)
    }
    
    private func policy(revision: Int64, hosts: [String] = ["ads.example", "*.tracker.example"]) -> SecurityPolicy {
        SecurityPolicy(
            identifier: "url-filter-test",
            revision: revision,
            mode: .enforce,
            defaultAction: .allow,
            rules: [.fixture(.deny, match: PolicyMatch(destinationHosts: hosts))]
        )
    }
    
    private func prefilter(of policy: SecurityPolicy) throws -> URLFilterPrefilter {
        try #require(URLFilterPrefilter(keywords: URLFilterKeywords.compile(policy).keywords))
    }
    
    private func record(of policy: SecurityPolicy) throws -> URLFilterAcceptedPolicy {
        try #require(URLFilterAcceptedPolicy(policy: policy, prefilter: prefilter(of: policy)))
    }
    
    /// What `URLFilterAcceptedPolicy.load` returns for the record of `policy`.
    private func accepted(_ policy: SecurityPolicy) throws -> URLFilterAcceptedPolicy.Loaded {
        let loaded = try record(of: policy).classified()
        guard case .accepted = loaded else {
            Issue.record("the record of the policy is not usable")
            return loaded
        }
        return loaded
    }
    
    private func floor(of policy: SecurityPolicy) throws -> URLFilterAcceptedPolicy.Loaded {
        try .floor(revision: policy.revision, tag: prefilter(of: policy).tag)
    }
    
    private let empty = URLFilterPrefilter(keywords: [])
    
    @Test
    func `No file and no earlier policy gives the empty prefilter, so nothing is blocked`() throws {
        let decision = try decide(.absent)
        
        #expect(decision.source == .empty)
        #expect(decision.prefilter == empty)
        #expect(decision.prefilter?.contains("ads.example") == false)
        #expect(decision.record == nil)
        #expect(decision.reason == nil)
    }
    
    @Test
    func `No file after an accepted policy serves the accepted copy and does not throw`() throws {
        let earlier = try prefilter(of: denyAds)
        
        let decision = try decide(.absent, accepted: accepted(denyAds))
        
        #expect(decision.source == .acceptedCopy)
        #expect(decision.prefilter == earlier)
        #expect(decision.record == nil)
        #expect(decision.reason == .missingAfterAccepted)
        #expect(try decide(.absent, accepted: accepted(denyAds), existingTag: earlier.tag).prefilter == nil)
    }
    
    @Test(arguments: [
        URLFilterPolicyReader.Refusal.unreadable, .tooLarge, .invalid(.malformed), .tooManyKeywords,
        .staleRevision, .conflictingRevision, .acceptedRecordUnreadable
    ])
    func `A refused document with an accepted policy serves the copy and reports the refusal`(_ refusal: URLFilterPolicyReader.Refusal) throws {
        let earlier = try prefilter(of: denyAds)
        
        let decision = try decide(.refused(refusal), accepted: accepted(denyAds))
        let held = try decide(.refused(refusal), accepted: accepted(denyAds), existingTag: earlier.tag)
        
        #expect(decision.source == .acceptedCopy)
        #expect(decision.prefilter == earlier)
        #expect(decision.record == nil)
        #expect(decision.reason == refusal)
        #expect(held.prefilter == nil)
        #expect(held.reason == refusal)
    }
    
    @Test(arguments: [
        URLFilterPolicyReader.Refusal.unreadable, .tooLarge, .invalid(.malformed), .tooManyKeywords, .staleRevision
    ])
    func `A refused document with no accepted policy gives the empty prefilter and reports the refusal`(_ refusal: URLFilterPolicyReader.Refusal) throws {
        let decision = try decide(.refused(refusal))
        let held = try decide(.refused(refusal), existingTag: #require(empty).tag)
        
        #expect(decision.source == .empty)
        #expect(decision.prefilter == empty)
        #expect(decision.record == nil)
        #expect(decision.reason == refusal)
        #expect(held.prefilter == nil)
    }
    
    @Test
    func `A first policy gives the filter of its keywords and a record to store`() throws {
        let decision = try decide(.accepted(denyAds))
        
        #expect(decision.source == .appGroup)
        #expect(decision.prefilter == URLFilterPrefilter(keywords: ["ads.example", "tracker.example"]))
        #expect(decision.prefilter?.contains("ads.example") == true)
        #expect(decision.prefilter?.contains("tracker.example") == true)
        #expect(decision.prefilter?.contains("docs.example") == false)
        #expect(try decision.record == record(of: denyAds))
        #expect(decision.reason == nil)
    }
    
    @Test
    func `A higher revision is accepted and replaces the record`() throws {
        let newer = policy(revision: 3, hosts: ["other.example"])
        
        let decision = try decide(.accepted(newer), accepted: accepted(policy(revision: 2)))
        
        #expect(decision.source == .appGroup)
        #expect(decision.prefilter == URLFilterPrefilter(keywords: ["other.example"]))
        #expect(try decision.record == record(of: newer))
        #expect(decision.reason == nil)
    }
    
    @Test
    func `A lower revision is a replay, so the accepted copy is served even with other valid content`() throws {
        let current = policy(revision: 5)
        let earlier = try prefilter(of: current)
        
        for replay in [policy(revision: 4), policy(revision: 1, hosts: ["old.example"])] {
            let decision = try decide(.accepted(replay), accepted: accepted(current))
            
            #expect(decision.source == .acceptedCopy)
            #expect(decision.prefilter == earlier)
            #expect(decision.record == nil)
            #expect(decision.reason == .staleRevision)
        }
    }
    
    @Test
    func `An equal revision with the same keywords is accepted and stores nothing new`() throws {
        let decision = try decide(.accepted(denyAds), accepted: accepted(denyAds))
        
        #expect(decision.source == .appGroup)
        #expect(decision.prefilter != nil)
        #expect(decision.record == nil)
        #expect(decision.reason == nil)
    }
    
    @Test
    func `An equal revision with other keywords serves the accepted copy`() throws {
        let swapped = policy(revision: denyAds.revision, hosts: ["swapped.example"])
        
        let decision = try decide(.accepted(swapped), accepted: accepted(denyAds))
        
        #expect(decision.source == .acceptedCopy)
        #expect(try decision.prefilter == prefilter(of: denyAds))
        #expect(decision.prefilter?.contains("swapped.example") == false)
        #expect(decision.reason == .conflictingRevision)
    }
    
    @Test
    func `An unchanged tag gives no prefilter but still gives the record to store`() throws {
        let tag = try prefilter(of: denyAds).tag
        
        let first = try decide(.accepted(denyAds), existingTag: tag)
        let later = try decide(.accepted(denyAds), accepted: accepted(denyAds), existingTag: tag)
        
        #expect(first.prefilter == nil)
        #expect(try first.record == record(of: denyAds))
        #expect(later.prefilter == nil)
        #expect(later.record == nil)
    }
    
    @Test
    func `A changed or missing tag gives the prefilter`() throws {
        let expected = try prefilter(of: denyAds)
        
        #expect(try decide(.accepted(denyAds), existingTag: "v1-stale").prefilter == expected)
        #expect(try decide(.accepted(denyAds), existingTag: "").prefilter == expected)
        #expect(try decide(.accepted(denyAds), existingTag: nil).prefilter == expected)
    }
    
    @Test
    func `The empty prefilter is also skipped when the system already holds it`() throws {
        let tag = try #require(empty).tag
        
        #expect(try decide(.absent, existingTag: tag).prefilter == nil)
    }
    
    @Test
    func `An audit policy gives the empty prefilter and still advances the record`() throws {
        let audit = SecurityPolicy(identifier: "audit", revision: 2, mode: .audit, defaultAction: .allow, rules: denyAds.rules)
        
        let decision = try decide(.accepted(audit))
        
        #expect(decision.prefilter == empty)
        #expect(decision.record?.revision == 2)
    }
    
    private var tooManyKeywords: SecurityPolicy {
        testPolicy(revision: 9, denying(hostCount: URLFilterPrefilter.maximumKeywordCount + 1).rules)
    }
    
    @Test
    func `A policy built past the bound is not adopted, so the filter does not grow`() throws {
        let none = try decide(.accepted(tooManyKeywords))
        let kept = try decide(.accepted(tooManyKeywords), accepted: accepted(denyAds))
        
        #expect(none.source == .empty)
        #expect(none.reason == .tooManyKeywords)
        #expect(kept.source == .acceptedCopy)
        #expect(kept.reason == .tooManyKeywords)
        #expect(try kept.prefilter == prefilter(of: denyAds))
    }
    
    // MARK: - Floor: a record without a document that still validates
    
    @Test
    func `A floor refuses a lower revision and an equal one with other keywords, and holds what the system has`() throws {
        let floor = try floor(of: policy(revision: 5))
        let held = try prefilter(of: policy(revision: 5)).tag
        let refused = [
            (policy(revision: 4), URLFilterPolicyReader.Refusal.staleRevision),
            (policy(revision: 1, hosts: ["old.example"]), .staleRevision),
            (policy(revision: 5, hosts: ["swapped.example"]), .conflictingRevision)
        ]
        
        for (replay, reason) in refused {
            let decision = try decide(.accepted(replay), accepted: floor, existingTag: held)
            
            #expect(decision.source == .held)
            #expect(decision.prefilter == nil)
            #expect(decision.record == nil)
            #expect(decision.reason == reason)
            #expect(throws: URLFilterPolicyReader.Refusal.noUsablePolicy) {
                try decide(.accepted(replay), accepted: floor)
            }
        }
    }
    
    @Test
    func `A floor adopts an equal revision with the same keywords and a higher one, and rewrites the record`() throws {
        let floor = try floor(of: policy(revision: 5))
        let same = policy(revision: 5)
        let higher = policy(revision: 6, hosts: ["next.example"])
        
        let equal = try decide(.accepted(same), accepted: floor)
        let above = try decide(.accepted(higher), accepted: floor)
        
        #expect(equal.source == .appGroup)
        #expect(try equal.record == record(of: same))
        #expect(equal.reason == nil)
        #expect(above.source == .appGroup)
        #expect(try above.record == record(of: higher))
        #expect(above.prefilter?.contains("next.example") == true)
    }
    
    @Test(arguments: [URLFilterPolicyReader.Outcome.absent, .refused(.unreadable), .refused(.tooLarge), .refused(.invalid(.malformed))])
    func `A floor with a document that is not acceptable holds what the system has, or throws when it has nothing`(_ outcome: URLFilterPolicyReader.Outcome) throws {
        let floor = try floor(of: policy(revision: 5))
        
        let decision = try decide(outcome, accepted: floor, existingTag: "v1-held")
        
        #expect(decision.source == .held)
        #expect(decision.prefilter == nil)
        #expect(decision.record == nil)
        #expect(decision.reason != nil)
        #expect(throws: URLFilterPolicyReader.Refusal.noUsablePolicy) {
            try decide(outcome, accepted: floor)
        }
    }
    
    @Test
    func `A record from before documents were kept is a floor for the revision it holds`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("old-record-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("accepted.json")
        let demo = policy(revision: 4, hosts: ["blocked.wardaxis.test"])
        let tag = try prefilter(of: demo).tag
        try Data(#"{"tag":"\#(tag)","revision":4}"#.utf8).write(to: file)
        
        let loaded = URLFilterAcceptedPolicy.load(from: file)
        
        #expect(loaded == .floor(revision: 4, tag: tag))
        // Replayed older document: held, not adopted. The same document: adopted, record rewritten.
        let replay = try decide(.accepted(policy(revision: 3, hosts: ["weak.example"])), accepted: loaded, existingTag: tag)
        #expect(replay.source == .held)
        #expect(replay.reason == .staleRevision)
        let same = try decide(.accepted(demo), accepted: loaded, existingTag: tag)
        #expect(same.source == .appGroup)
        #expect(same.prefilter == nil)
        let rewritten = try #require(same.record)
        #expect(rewritten.revision == 4)
        #expect(rewritten.tag == tag)
        #expect(rewritten.save(to: file))
        let expectedPrefilter = try prefilter(of: demo)
        #expect(URLFilterAcceptedPolicy.load(from: file) == .accepted(rewritten, rebuilt: expectedPrefilter))
    }
    
    @Test
    func `The record of the iPhone check, as the extension found it, is a floor and accepts its document`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("old-record-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("accepted.json")
        try Data(#"{"tag":"v1-09f30f07b668742e-15","revision":4}"#.utf8).write(to: file)
        
        let loaded = URLFilterAcceptedPolicy.load(from: file)
        
        #expect(loaded == .floor(revision: 4, tag: "v1-09f30f07b668742e-15"))
        // The document of an older revision is refused, so the extension no longer loops on it.
        let replay = try decide(.accepted(policy(revision: 3)), accepted: loaded, existingTag: "v1-09f30f07b668742e-15")
        #expect(replay.source == .held)
        #expect(replay.reason == .staleRevision)
        // A document at or above the floor, with the same keywords at an equal revision, is adopted.
        let higher = try decide(.accepted(policy(revision: 5)), accepted: loaded)
        #expect(higher.source == .appGroup)
        #expect(higher.record?.revision == 5)
    }
    
    // MARK: - Damaged record
    
    @Test
    func `An unreadable record is replaced by a document that passes every check`() throws {
        let newer = policy(revision: 1, hosts: ["fresh.example"])
        
        let decision = try decide(.accepted(newer), accepted: .unreadable)
        
        #expect(decision.source == .appGroup)
        #expect(decision.prefilter == URLFilterPrefilter(keywords: ["fresh.example"]))
        #expect(try decision.record == record(of: newer))
        #expect(decision.reason == .acceptedRecordUnreadable)
    }
    
    @Test(arguments: [URLFilterPolicyReader.Outcome.absent, .refused(.unreadable), .refused(.tooLarge), .refused(.invalid(.malformed))])
    func `An unreadable record and a document that is not acceptable holds what the system has, or throws when it has nothing`(_ outcome: URLFilterPolicyReader.Outcome) throws {
        let decision = try decide(outcome, accepted: .unreadable, existingTag: "v1-held")
        
        #expect(decision.source == .held)
        #expect(decision.prefilter == nil)
        #expect(decision.record == nil)
        #expect(decision.reason == .noUsablePolicy)
        #expect(throws: URLFilterPolicyReader.Refusal.noUsablePolicy) {
            try decide(outcome, accepted: .unreadable)
        }
    }
    
    @Test
    func `A record whose stored document was tampered with is a floor, not a policy to serve`() throws {
        let genuine = try record(of: denyAds)
        let otherRevision = try record(of: policy(revision: 99)).document
        let tampered = [
            URLFilterAcceptedPolicy(revision: genuine.revision, tag: genuine.tag, document: otherRevision),
            URLFilterAcceptedPolicy(revision: genuine.revision, tag: genuine.tag, document: Data("{}".utf8)),
            URLFilterAcceptedPolicy(revision: genuine.revision, tag: genuine.tag, document: Data())
        ]
        
        for record in tampered {
            let loaded = record.classified()
            #expect(loaded == .floor(revision: genuine.revision, tag: genuine.tag))
            // Its revision still stops a replay, and a document above it is adopted.
            #expect(try decide(.accepted(policy(revision: 1)), accepted: loaded, existingTag: "v1-held").source == .held)
            let higher = try decide(.accepted(policy(revision: genuine.revision + 1)), accepted: loaded)
            #expect(higher.source == .appGroup)
            #expect(higher.record != nil)
        }
    }
    
    // MARK: - Record unavailable
    
    @Test
    func `An unavailable record adopts nothing and replaces nothing`() throws {
        let documents: [URLFilterPolicyReader.Outcome] = [.absent, .refused(.unreadable), .accepted(denyAds), .accepted(policy(revision: 9, hosts: ["new.example"]))]
        
        for outcome in documents {
            let held = try decide(outcome, accepted: .unavailable, existingTag: "v1-held")
            
            #expect(held.source == .held)
            #expect(held.prefilter == nil)
            #expect(held.record == nil)
            #expect(held.reason == .acceptedRecordUnavailable)
            #expect(throws: URLFilterPolicyReader.Refusal.acceptedRecordUnavailable) {
                try decide(outcome, accepted: .unavailable)
            }
        }
    }
    
    // MARK: - Record not stored
    
    @Test
    func `A document whose record cannot be stored is not adopted over a usable copy`() throws {
        let newer = policy(revision: 6, hosts: ["newer.example"])
        let current = try accepted(denyAds)
        let held = try prefilter(of: denyAds)
        
        // The caller's second question after `record.save` failed.
        let first = try decide(.accepted(newer), accepted: current)
        #expect(first.record != nil)
        let after = try decide(.accepted(newer), accepted: current, recordStorable: false)
        let afterHeld = try decide(.accepted(newer), accepted: current, existingTag: held.tag, recordStorable: false)
        
        #expect(after.source == .acceptedCopy)
        #expect(after.prefilter == held)
        #expect(after.record == nil)
        #expect(after.reason == .acceptedRecordNotStored)
        #expect(afterHeld.prefilter == nil)
    }
    
    @Test
    func `With no usable copy a document whose record cannot be stored is adopted without a record`() throws {
        let newer = policy(revision: 6, hosts: ["newer.example"])
        let earlier = try [URLFilterAcceptedPolicy.Loaded.none, .unreadable, floor(of: policy(revision: 5))]
        
        for loaded in earlier {
            let decision = try decide(.accepted(newer), accepted: loaded, recordStorable: false)
            
            #expect(decision.source == .appGroup)
            #expect(try decision.prefilter == prefilter(of: newer))
            #expect(decision.record == nil)
            #expect(decision.reason == .acceptedRecordNotStored)
        }
    }
    
    @Test
    func `A stored record that already holds the revision needs no storing, so the flag changes nothing`() throws {
        let decision = try decide(.accepted(denyAds), accepted: accepted(denyAds), recordStorable: false)
        
        #expect(decision.source == .appGroup)
        #expect(decision.record == nil)
        #expect(decision.reason == nil)
    }
    
    @Test
    func `A policy that cannot be written as a record follows the same rule`() throws {
        // Valid enough for the reader's outcome type, refused by the writer's own validation.
        let unwritable = SecurityPolicy(identifier: "", revision: 8, mode: .enforce, defaultAction: .allow, rules: denyAds.rules)
        
        let kept = try decide(.accepted(unwritable), accepted: accepted(denyAds))
        let none = try decide(.accepted(unwritable))
        
        #expect(kept.source == .acceptedCopy)
        #expect(kept.reason == .acceptedRecordNotStored)
        #expect(none.source == .appGroup)
        #expect(none.record == nil)
        #expect(none.reason == .acceptedRecordNotStored)
    }
    
    @Test
    func `A record that fails to save on disk leads to the earlier policy`() throws {
        let workspace = try Workspace()
        let blocker = try workspace.write(Data(), as: "blocker")
        let target = blocker.appendingPathComponent("Private").appendingPathComponent("accepted.json")
        let current = try accepted(denyAds)
        let newer = policy(revision: 6, hosts: ["newer.example"])
        
        let decision = try decide(.accepted(newer), accepted: current)
        let record = try #require(decision.record)
        
        #expect(!record.save(to: target))
        let fallback = try decide(.accepted(newer), accepted: current, recordStorable: false)
        #expect(fallback.source == .acceptedCopy)
        #expect(try fallback.prefilter == prefilter(of: denyAds))
    }
    
    // MARK: - Adopting with the record on disk
    
    private func adopt(_ policy: SecurityPolicy, recordAt url: URL) throws -> URLFilterPolicyReader.Decision {
        try URLFilterPolicyReader.adopt(.accepted(policy), accepted: URLFilterAcceptedPolicy.load(from: url), recordURL: url, existingTag: nil)
    }
    
    @Test
    func `Adopting a policy stores its record before the caller serves it`() throws {
        let workspace = try Workspace()
        
        let decision = try adopt(policy(revision: 6), recordAt: workspace.record)
        
        #expect(decision.source == .appGroup)
        #expect(decision.reason == nil)
        #expect(try URLFilterAcceptedPolicy.load(from: workspace.record) == accepted(policy(revision: 6)))
    }
    
    @Test
    func `Adopting with a record that cannot be saved keeps serving the earlier policy`() throws {
        let workspace = try Workspace()
        #expect(try record(of: denyAds).save(to: workspace.record))
        try FileManager.default.moveItem(at: workspace.record, to: workspace.unstorableRecord)
        
        let decision = try adopt(policy(revision: 6, hosts: ["newer.example"]), recordAt: workspace.unstorableRecord)
        
        #expect(decision.source == .acceptedCopy)
        #expect(decision.reason == .acceptedRecordNotStored)
        #expect(try decision.prefilter == prefilter(of: denyAds))
        #expect(try URLFilterAcceptedPolicy.load(from: workspace.unstorableRecord) == accepted(denyAds))
    }
    
    @Test
    func `Adopting with no earlier policy and a record that cannot be saved serves the document without one`() throws {
        let workspace = try Workspace()
        let newer = policy(revision: 6, hosts: ["newer.example"])
        
        let decision = try adopt(newer, recordAt: workspace.unstorableRecord)
        
        #expect(decision.source == .appGroup)
        #expect(decision.record == nil)
        #expect(decision.reason == .acceptedRecordNotStored)
        #expect(try decision.prefilter == prefilter(of: newer))
        #expect(URLFilterAcceptedPolicy.load(from: workspace.unstorableRecord) == .none)
    }
    
    // MARK: - Documents in the App Group that must not stop the filter
    
    enum Tamper: CaseIterable, CustomTestStringConvertible, Sendable {
        case staleRevision
        case sameRevisionOtherContent
        case deleted
        case oversize
        case symbolicLink
        case danglingSymbolicLink
        case directory
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        case fifo
#endif
        case malformed
        case empty
        case invalidPolicy
        case unknownVersion
        
        var testDescription: String {
            "\(self)"
        }
        
        /// A document a group member could write that is valid in itself.
        var isValidDocument: Bool {
            self == .staleRevision || self == .sameRevisionOtherContent
        }
        
        func apply(in workspace: Workspace) throws -> URL {
            let url = workspace.directory.appendingPathComponent("policy.json")
            switch self {
            case .staleRevision:
                try SchemaCodec.encode(SecurityPolicy(identifier: "url-filter-test", revision: 1, mode: .enforce, defaultAction: .allow, rules: denyAds.rules)).write(to: url)
            case .sameRevisionOtherContent:
                try SchemaCodec.encode(SecurityPolicy(
                    identifier: "url-filter-test",
                    revision: denyAds.revision,
                    mode: .enforce,
                    defaultAction: .allow,
                    rules: [.fixture(.deny, match: PolicyMatch(destinationHosts: ["swapped.example"]))]
                )).write(to: url)
            case .deleted:
                break
            case .oversize:
                try ProviderPolicyDocument.oversizeBytes.write(to: url)
            case .symbolicLink:
                let target = try workspace.write(SchemaCodec.encode(denyAds), as: "target.json")
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
            case .danglingSymbolicLink:
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: workspace.missing)
            case .directory:
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            case .fifo:
                #expect(mkfifo(url.path, 0o600) == 0)
#endif
            case .malformed:
                try Data("not json".utf8).write(to: url)
            case .empty:
                try Data().write(to: url)
            case .invalidPolicy:
                try Fixture.data("policy-uppercase-host").write(to: url)
            case .unknownVersion:
                try Fixture.data("policy-unknown-version").write(to: url)
            }
            return url
        }
    }
    
    @Test(arguments: Tamper.allCases)
    func `With an accepted policy no App Group document stops the filter or changes what it runs`(_ tamper: Tamper) throws {
        let workspace = try Workspace()
        let outcome = try URLFilterPolicyReader.read(at: tamper.apply(in: workspace))
        let held = try prefilter(of: denyAds)
        
        let fresh = try decide(outcome, accepted: accepted(denyAds))
        let sameTag = try decide(outcome, accepted: accepted(denyAds), existingTag: held.tag)
        let otherTag = try decide(outcome, accepted: accepted(denyAds), existingTag: "v1-something-else")
        
        #expect(fresh.source == .acceptedCopy)
        #expect(fresh.prefilter == held)
        #expect(fresh.prefilter?.bits == held.bits)
        #expect(fresh.record == nil)
        #expect(fresh.reason != nil)
        #expect(sameTag.prefilter == nil)
        #expect(sameTag.source == .acceptedCopy)
        #expect(otherTag.prefilter == held)
    }
    
    @Test(arguments: Tamper.allCases)
    func `With no accepted policy an unacceptable App Group document gives the empty prefilter`(_ tamper: Tamper) throws {
        let workspace = try Workspace()
        let outcome = try URLFilterPolicyReader.read(at: tamper.apply(in: workspace))
        let emptyTag = try #require(empty).tag
        
        // Two documents are valid in themselves: the revision rule only applies after an accept.
        let decision = try decide(outcome)
        let held = try decide(outcome, existingTag: emptyTag)
        
        if tamper.isValidDocument {
            #expect(decision.source == .appGroup)
            #expect(decision.record != nil)
        } else {
            #expect(decision.source == .empty)
            #expect(decision.prefilter == empty)
            #expect(decision.record == nil)
            #expect(held.prefilter == nil)
        }
    }
    
    @Test(arguments: Tamper.allCases)
    func `With a floor only record no App Group document stops the filter or lowers the revision`(_ tamper: Tamper) throws {
        let workspace = try Workspace()
        let outcome = try URLFilterPolicyReader.read(at: tamper.apply(in: workspace))
        let floor = try floor(of: denyAds)
        let held = try prefilter(of: denyAds).tag
        
        // The stale document and the one with other keywords are exactly what the floor refuses.
        let decision = try decide(outcome, accepted: floor, existingTag: held)
        
        #expect(decision.source == .held)
        #expect(decision.prefilter == nil)
        #expect(decision.record == nil)
        #expect(decision.reason != nil)
    }
    
    @Test
    func `A file goes through to its decision`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(SchemaCodec.encode(denyAds))
        
        let decision = try decide(URLFilterPolicyReader.read(at: url))
        
        #expect(decision.prefilter?.contains("ads.example") == true)
    }
    
    @Test
    func `A replayed document from the container serves the newer policy that was accepted`() throws {
        let workspace = try Workspace()
        let newer = try workspace.write(SchemaCodec.encode(policy(revision: 7)), as: "new.json")
        let replay = try workspace.write(SchemaCodec.encode(policy(revision: 3, hosts: ["weak.example"])), as: "old.json")
        
        let first = try decide(URLFilterPolicyReader.read(at: newer))
        let stored = try #require(first.record).classified()
        let replayed = try decide(URLFilterPolicyReader.read(at: replay), accepted: stored)
        
        #expect(replayed.source == .acceptedCopy)
        #expect(replayed.reason == .staleRevision)
        #expect(replayed.prefilter == first.prefilter)
        #expect(replayed.prefilter?.contains("weak.example") == false)
    }
    
    @Test
    func `A higher revision from the container is still accepted after refusals`() throws {
        let workspace = try Workspace()
        let current = try accepted(policy(revision: 7))
        let higher = try workspace.write(SchemaCodec.encode(policy(revision: 8, hosts: ["next.example"])))
        
        let decision = try decide(URLFilterPolicyReader.read(at: higher), accepted: current)
        
        #expect(decision.source == .appGroup)
        #expect(decision.reason == nil)
        #expect(decision.prefilter?.contains("next.example") == true)
        #expect(decision.record?.revision == 8)
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test(.enabled(if: getuid() != 0))
    func `A document the system cannot read now is a refusal, not a reason to stop`() throws {
        let workspace = try Workspace()
        let url = try workspace.write(SchemaCodec.encode(denyAds))
        #expect(chmod(url.path, 0) == 0)
        defer { _ = chmod(url.path, 0o600) }
        
        let outcome = URLFilterPolicyReader.read(at: url)
        let decision = try decide(outcome, accepted: accepted(denyAds))
        
        #expect(outcome == .refused(.unreadable))
        #expect(decision.source == .acceptedCopy)
    }
#endif

    @Test
    func `The sources and reasons are fixed text`() {
        typealias Source = URLFilterPolicyReader.Decision.Source
        #expect(Source.appGroup.logDescription == "policy file")
        #expect(Source.acceptedCopy.logDescription == "accepted policy copy")
        #expect(Source.empty.logDescription == "empty prefilter")
        #expect(Source.held.logDescription == "prefilter the system holds")
        #expect(URLFilterPolicyReader.Refusal.acceptedRecordNotStored.logDescription == "accepted policy record not stored")
        #expect(URLFilterPolicyReader.Refusal.noUsablePolicy.logDescription == "no accepted policy to serve and policy file not acceptable")
        #expect(URLFilterPolicyReader.Refusal.acceptedRecordUnavailable.logDescription == "accepted policy record temporarily unavailable")
    }
}
