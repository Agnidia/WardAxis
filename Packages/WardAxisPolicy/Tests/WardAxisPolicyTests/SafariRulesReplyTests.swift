//
//  SafariRulesReplyTests.swift
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

private typealias Tamper = URLFilterPolicyReaderTests.Tamper

private func reply(to outcome: URLFilterPolicyReader.Outcome, isWithdrawn: Bool = false, in workspace: Workspace) -> SafariRulesReply {
    SafariRulesReply(outcome, isWithdrawn: isWithdrawn, recordURL: workspace.record)
}

private func reply(toFileAt url: URL, in workspace: Workspace) -> SafariRulesReply {
    reply(to: URLFilterPolicyReader.read(at: url), in: workspace)
}

/// The reply of an extension that never accepted a policy.
private func reply(toDocument data: Data) throws -> SafariRulesReply {
    let workspace = try Workspace()
    return try reply(toFileAt: workspace.write(data), in: workspace)
}

/// Leaves `policy` as the accepted one, as an earlier reply does.
private func accept(_ policy: SecurityPolicy, in workspace: Workspace, sourceLocation: SourceLocation = #_sourceLocation) throws {
    #expect(
        try reply(to: .accepted(policy), in: workspace) == .rules(compiled(policy), .document(isNew: true, fault: nil)),
        sourceLocation: sourceLocation
    )
}

private func recorded(in workspace: Workspace) -> SecurityPolicy? {
    guard case .accepted(let record, _) = URLFilterAcceptedPolicy.load(from: workspace.record) else {
        return nil
    }
    return record.policy()
}

/// The App Group documents an extension must not adopt over an accepted ``denyAds``.
private let notAdoptable = Tamper.allCases.filter { $0 != .deleted }

private func refusal(for tamper: Tamper, outcome: URLFilterPolicyReader.Outcome) throws -> URLFilterPolicyReader.Refusal {
    switch tamper {
    case .staleRevision:
        return .staleRevision
    case .sameRevisionOtherContent:
        return .conflictingRevision
    default:
        guard case .refused(let refusal) = outcome else {
            return try #require(nil, "the reader accepted \(tamper)")
        }
        return refusal
    }
}

/// The script gets the status and nothing about why, so it cannot act on the reason.
private func expectRulesStay(
    _ reply: SafariRulesReply,
    because reason: SafariRulesReply.Reason,
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    #expect(reply == .unchanged(reason), sourceLocation: sourceLocation)
    #expect(try reply.jsonString() == #"{"status":"unchanged"}"#, sourceLocation: sourceLocation)
}

@Suite("Safari rules request")
struct SafariRulesRequestTests {
    @Test
    func `Only the exact request is answered`() {
        #expect(SafariRulesRequest(message: ["request": "rules"]) == .rules)
    }
    
    @Test
    func `Another key, value or type is refused`() {
        let refused: [Any?] = [
            nil,
            "rules",
            ["rules"],
            [String: String](),
            ["request": "policy"],
            ["Request": "rules"],
            ["request": 1],
            ["request": ["rules"]],
            ["request": "rules", "extra": "1"],
            ["request": "rules", "extra": 1] as [String: Any]
        ]
        
        for message in refused {
            #expect(SafariRulesRequest(message: message) == nil, "\(String(describing: message))")
        }
    }
    
    @Test(arguments: [("installed", SafariRulesStatus.Installation.installed), ("failed", .failed)])
    func `An exact install report names its outcome and policy`(_ report: String, _ installation: SafariRulesStatus.Installation) {
        #expect(SafariRulesRequest(message: ["report": report, "policy": "7"]) == .report(installation, .revision(7)))
        #expect(SafariRulesRequest(message: ["report": report, "policy": "withdrawn"]) == .report(installation, .withdrawn))
    }
    
    @Test
    func `A report with another key, value or type, or mixed with a request, is refused`() {
        let refused: [Any?] = [
            ["report": "installed"],
            ["policy": "7"],
            ["report": "installed", "revision": "7"],
            ["Report": "installed", "policy": "7"],
            ["report": "installed", "policy": "7", "extra": "1"],
            ["report": "pending", "policy": "7"],
            ["report": "Installed", "policy": "7"],
            ["report": "", "policy": "7"],
            ["report": "installed", "policy": "07"],
            ["report": "installed", "policy": ""],
            ["report": "installed", "policy": 7] as [String: Any],
            ["report": true, "policy": "7"] as [String: Any],
            ["report": "installed", "policy": ["7"]] as [String: Any],
            ["request": "rules", "report": "installed"],
            ["request": "rules", "policy": "7"],
            ["request": "rules", "report": "installed", "policy": "7"]
        ]
        
        for message in refused {
            #expect(SafariRulesRequest(message: message) == nil, "\(String(describing: message))")
        }
    }
    
    @Test(arguments: [
        ("withdrawn", SafariServedPolicy.withdrawn),
        ("1", .revision(1)),
        ("9223372036854775807", .revision(.max))
    ])
    func `A served policy has one spelling, both ways`(_ text: String, _ policy: SafariServedPolicy) {
        #expect(SafariServedPolicy(text: text) == policy)
        #expect(policy.text == text)
    }
    
    @Test(arguments: [
        "", "0", "07", "+7", " 7", "7 ", "7\n", "7.0", "7e0", "0x7", "-1", "7\u{0}",
        "9223372036854775808", "10000000000000000000", "Withdrawn", "withdrawn ", "\u{FF17}", "\u{0667}"
    ])
    func `Another spelling of a served policy is refused`(_ text: String) {
        #expect(SafariServedPolicy(text: text) == nil)
    }
}

@Suite("Safari rules reply")
struct SafariRulesReplyTests {
    @Test
    func `An accepted document gives the rules of its policy`() throws {
        let accepted = try reply(toDocument: SchemaCodec.encode(denyAds))
        
        #expect(try accepted == .rules(compiled(denyAds), .document(isNew: true, fault: nil)))
    }
    
    @Test
    func `No file leaves the installed rules, so a deletion lifts no block`() throws {
        let workspace = try Workspace()
        
        try expectRulesStay(reply(toFileAt: workspace.missing, in: workspace), because: .noPolicyFile)
    }
    
    @Test
    func `An oversize document leaves the installed rules`() throws {
        try expectRulesStay(
            reply(toDocument: ProviderPolicyDocument.oversizeBytes),
            because: .refused(.tooLarge)
        )
    }
    
    @Test
    func `A truncated document leaves the installed rules`() throws {
        let valid = try SchemaCodec.encode(denyAds)
        
        let truncated = try reply(toDocument: Data(valid.prefix(valid.count / 2)))
        
        guard case .unchanged(let reason) = truncated, case .refused(.invalid) = reason else {
            Issue.record("a truncated document gave \(truncated)")
            return
        }
        try expectRulesStay(truncated, because: reason)
    }
    
    @Test
    func `A policy that fails validation leaves the installed rules`() throws {
        try expectRulesStay(
            reply(toDocument: Fixture.data("policy-uppercase-host")),
            because: .refused(.invalid(.invalid(SchemaViolation(
                path: "$.body.rules[0].match.destinationHosts[1]",
                reason: .malformedHost
            ))))
        )
    }
    
    @Test
    func `A symbolic link to a valid document leaves the installed rules`() throws {
        let workspace = try Workspace()
        let target = try workspace.write(SchemaCodec.encode(denyAds), as: "target.json")
        let link = workspace.directory.appendingPathComponent("policy.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        
        try expectRulesStay(reply(toFileAt: link, in: workspace), because: .refused(.unreadable))
    }
    
    @Test
    func `A policy over the rule limit leaves the installed rules`() throws {
        let workspace = try Workspace()
        
        try expectRulesStay(
            reply(to: .accepted(denying(hostCount: 30_001)), in: workspace),
            because: .refused(.tooManyKeywords)
        )
        #expect(URLFilterAcceptedPolicy.load(from: workspace.record) == .none)
    }
    
    @Test
    func `An audit policy replaces the installed rules with an empty list`() throws {
        let audit = testPolicy(mode: .audit, denyAds.rules)
        
        let accepted = try reply(toDocument: SchemaCodec.encode(audit))
        
        #expect(try accepted.jsonString() == #"{"policy":"2","rules":[],"status":"rules"}"#)
    }
    
    // MARK: - Accepted policy (ADR 0043 D2)
    
    @Test
    func `A newer revision replaces the rules, and its record is saved by the time of the reply`() throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        let newer = denying("new.example", revision: 3)
        
        let accepted = reply(to: .accepted(newer), in: workspace)
        
        #expect(try accepted == .rules(compiled(newer), .document(isNew: true, fault: nil)))
        #expect(recorded(in: workspace) == newer)
    }
    
    @Test
    func `The same revision and hosts again is not new and rewrites no record`() throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        let saved = try fileNumber(of: workspace.record)
        
        let again = reply(to: .accepted(denyAds), in: workspace)
        
        #expect(try again == .rules(compiled(denyAds), .document(isNew: false, fault: nil)))
        #expect(try fileNumber(of: workspace.record) == saved)
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: notAdoptable)
    func `After an accept, a document that is not adopted gives the rules of the accepted copy`(_ tamper: URLFilterPolicyReaderTests.Tamper) throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        let saved = try Data(contentsOf: workspace.record)
        let outcome = try URLFilterPolicyReader.read(at: tamper.apply(in: workspace))
        
        let kept = reply(to: outcome, in: workspace)
        
        #expect(try kept == .rules(compiled(denyAds), .acceptedCopy(refusal(for: tamper, outcome: outcome))))
        #expect(try kept.jsonString() == SafariRulesReply.rules(compiled(denyAds), .document(isNew: false, fault: nil)).jsonString())
        #expect(try Data(contentsOf: workspace.record) == saved)
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: notAdoptable.filter { !$0.isValidDocument })
    func `With no record, a refused document leaves the installed rules and records nothing`(_ tamper: URLFilterPolicyReaderTests.Tamper) throws {
        let workspace = try Workspace()
        let outcome = try URLFilterPolicyReader.read(at: tamper.apply(in: workspace))
        
        try expectRulesStay(reply(to: outcome, in: workspace), because: .refused(refusal(for: tamper, outcome: outcome)))
        #expect(URLFilterAcceptedPolicy.load(from: workspace.record) == .none)
    }
    
    @Test(arguments: [URLFilterPolicyReader.Refusal.tooManyKeywords, .noContainer])
    func `After an accept, a refusal with no document to blame still serves the accepted copy`(_ expected: URLFilterPolicyReader.Refusal) throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        let outcome: URLFilterPolicyReader.Outcome = expected == .noContainer ? .refused(.noContainer) : .accepted(denying(hostCount: 30_001))
        
        let kept = reply(to: outcome, in: workspace)
        
        #expect(try kept == .rules(compiled(denyAds), .acceptedCopy(expected)))
    }
    
    @Test
    func `A damaged record is replaced by a document that passes every check, and the fault is named`() throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        try Data("not a record".utf8).write(to: workspace.record)
        
        let accepted = reply(to: .accepted(denyAds), in: workspace)
        
        #expect(try accepted == .rules(compiled(denyAds), .document(isNew: true, fault: .acceptedRecordUnreadable)))
        #expect(recorded(in: workspace) == denyAds)
    }
    
    @Test
    func `A damaged record and a refused document leave the installed rules and the record`() throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        let damaged = Data("not a record".utf8)
        try damaged.write(to: workspace.record)
        
        try expectRulesStay(reply(to: .refused(.tooLarge), in: workspace), because: .refused(.noUsablePolicy))
        #expect(try Data(contentsOf: workspace.record) == damaged)
    }
    
    /// A record without a document: there is nothing to serve, and its revision is still the lowest one.
    private func writeFloor(of policy: SecurityPolicy, in workspace: Workspace) throws -> Data {
        let tag = try #require(URLFilterPrefilter(policy: policy)).tag
        let floor = Data(#"{"revision":\#(policy.revision),"tag":"\#(tag)"}"#.utf8)
        try FileManager.default.createDirectory(at: workspace.record.deletingLastPathComponent(), withIntermediateDirectories: true)
        try floor.write(to: workspace.record)
        return floor
    }
    
    @Test
    func `A floor only record lets no older, conflicting or refused document change the rules`() throws {
        let workspace = try Workspace()
        let floor = try writeFloor(of: denying("floor.example", revision: 7), in: workspace)
        let outcomes: [URLFilterPolicyReader.Outcome] = [
            .accepted(denying("floor.example", revision: 6)),
            .accepted(denying("other.example", revision: 7)),
            .refused(.unreadable)
        ]
        
        for outcome in outcomes {
            try expectRulesStay(reply(to: outcome, in: workspace), because: .refused(.noUsablePolicy))
        }
        
        #expect(try Data(contentsOf: workspace.record) == floor)
    }
    
    @Test(arguments: [7, 8] as [Int64])
    func `A floor only record adopts its own hosts again and a higher revision`(_ revision: Int64) throws {
        let workspace = try Workspace()
        _ = try writeFloor(of: denying("floor.example", revision: 7), in: workspace)
        let policy = denying("floor.example", revision: revision)
        
        let accepted = reply(to: .accepted(policy), in: workspace)
        
        #expect(try accepted == .rules(compiled(policy), .document(isNew: true, fault: nil)))
        #expect(recorded(in: workspace) == policy)
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test(.enabled(if: getuid() != 0))
    func `A record the system cannot read now changes nothing and is not replaced`() throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        let saved = try Data(contentsOf: workspace.record)
        #expect(chmod(workspace.record.path, 0) == 0)
        defer { _ = chmod(workspace.record.path, 0o600) }
        
        try expectRulesStay(
            reply(to: .accepted(denying("new.example", revision: 3)), in: workspace),
            because: .refused(.acceptedRecordUnavailable)
        )
        
        #expect(chmod(workspace.record.path, 0o600) == 0)
        #expect(try Data(contentsOf: workspace.record) == saved)
    }
#endif

    @Test
    func `A document whose record cannot be stored is not adopted over the accepted copy`() throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        try FileManager.default.moveItem(at: workspace.record, to: workspace.unstorableRecord)
        
        let kept = SafariRulesReply(.accepted(denying("new.example", revision: 3)), isWithdrawn: false, recordURL: workspace.unstorableRecord)
        
        #expect(try kept == .rules(compiled(denyAds), .acceptedCopy(.acceptedRecordNotStored)))
    }
    
    @Test
    func `A first document whose record cannot be stored is still served, with the fault named`() throws {
        let workspace = try Workspace()
        
        let accepted = SafariRulesReply(.accepted(denyAds), isWithdrawn: false, recordURL: workspace.unstorableRecord)
        
        #expect(try accepted == .rules(compiled(denyAds), .document(isNew: false, fault: .acceptedRecordNotStored)))
        #expect(URLFilterAcceptedPolicy.load(from: workspace.unstorableRecord) == .none)
    }
    
    @Test
    func `With no private directory no document is weighed`() throws {
        for outcome in [URLFilterPolicyReader.Outcome.accepted(denyAds), .refused(.unreadable)] {
            try expectRulesStay(SafariRulesReply(outcome, isWithdrawn: false, recordURL: nil), because: .noPrivateDirectory)
        }
    }
    
    // MARK: - Withdrawal (ADR 0043 D3)
    
    @Test
    func `A withdrawal clears the installed rules, with or without a private directory`() throws {
        let workspace = try Workspace()
        
        for recordURL in [workspace.record, nil] {
            let withdrawn = SafariRulesReply(.absent, isWithdrawn: true, recordURL: recordURL)
            
            #expect(withdrawn == .withdrawn)
            #expect(try withdrawn.jsonString() == #"{"policy":"withdrawn","rules":[],"status":"rules"}"#)
        }
        try expectRulesStay(SafariRulesReply(.absent, isWithdrawn: false, recordURL: nil), because: .noPolicyFile)
    }
    
    @Test(arguments: [true, false])
    func `No document after an accept never brings the accepted copy back, and keeps the record`(_ isWithdrawn: Bool) throws {
        let workspace = try Workspace()
        try accept(denyAds, in: workspace)
        let saved = try fileNumber(of: workspace.record)
        
        let answer = reply(to: .absent, isWithdrawn: isWithdrawn, in: workspace)
        
        #expect(answer == (isWithdrawn ? .withdrawn : .unchanged(.noPolicyFile)))
        #expect(recorded(in: workspace) == denyAds)
        #expect(try fileNumber(of: workspace.record) == saved)
    }
    
    @Test
    func `After a withdrawal an older policy is still refused and the same policy works again`() throws {
        let workspace = try Workspace()
        let current = denying("current.example", revision: 7)
        try accept(current, in: workspace)
        #expect(reply(to: .absent, isWithdrawn: true, in: workspace) == .withdrawn)
        
        let older = reply(to: .accepted(denying("weak.example", revision: 3)), in: workspace)
        let same = reply(to: .accepted(current), in: workspace)
        
        #expect(try older == .rules(compiled(current), .acceptedCopy(.staleRevision)))
        #expect(try same == .rules(compiled(current), .document(isNew: false, fault: nil)))
    }
    
    @Test
    func `An accepted document wins over a leftover marker`() throws {
        let workspace = try Workspace()
        
        let accepted = reply(to: .accepted(denyAds), isWithdrawn: true, in: workspace)
        
        #expect(try accepted == .rules(compiled(denyAds), .document(isNew: true, fault: nil)))
    }
    
    @Test
    func `A damaged or older document never brings withdrawn rules back`() throws {
        let workspace = try Workspace()
        let current = denying("current.example", revision: 7)
        try accept(current, in: workspace)
        
        #expect(reply(to: .refused(.unreadable), isWithdrawn: true, in: workspace) == .withdrawn)
        #expect(reply(to: .accepted(denying("weak.example", revision: 3)), isWithdrawn: true, in: workspace) == .withdrawn)
        #expect(recorded(in: workspace) == current)
    }
    
    @Test
    func `A withdrawal holds next to a refused document with no record`() throws {
        let workspace = try Workspace()
        
        #expect(reply(to: .refused(.tooLarge), isWithdrawn: true, in: workspace) == .withdrawn)
    }
    
    // MARK: - Log text
    
    @Test
    func `Each reason is logged as fixed text`() {
        #expect(SafariRulesReply.Reason.noPolicyFile.logDescription == "no policy file")
        #expect(SafariRulesReply.Reason.noPrivateDirectory.logDescription == "no private directory")
        #expect(SafariRulesReply.Reason.tooManyRules.logDescription == "policy needs too many rules")
        #expect(SafariRulesReply.Reason.refused(.tooLarge).logDescription == "policy file too large")
        #expect(SafariRulesReply.Reason.refused(.unreadable).logDescription == "policy file unreadable")
        #expect(SafariRulesReply.Reason.refused(.noContainer).logDescription == "no App Group container")
    }
    
    @Test
    func `A host the refused document carries never reaches the log text`() throws {
        let host = "secret-host.example"
        let valid = try String(decoding: SchemaCodec.encode(testPolicy([.fixture(.deny, match: hostMatch(host))])), as: UTF8.self)
        let documents = [
            // The host as a key: the decoder's error path quotes it.
            valid.replacingOccurrences(of: #""identifier":"#, with: #""\#(host)":1,"identifier":"#),
            // The host with a path: validation refuses the entry.
            valid.replacingOccurrences(of: host, with: "\(host)/private")
        ]
        
        for document in documents {
            #expect(document != valid)
            guard case .unchanged(let reason) = try reply(toDocument: Data(document.utf8)) else {
                Issue.record("the document was accepted")
                continue
            }
            #expect(!reason.logDescription.contains("secret-host"))
            #expect(reason.logDescription.hasPrefix("policy refused: "))
        }
    }
}
