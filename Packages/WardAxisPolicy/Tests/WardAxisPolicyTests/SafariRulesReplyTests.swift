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

private func reply(toFileAt url: URL) -> SafariRulesReply {
    SafariRulesReply(URLFilterPolicyReader.read(at: url))
}

private func reply(toDocument data: Data) throws -> SafariRulesReply {
    let workspace = try Workspace()
    return try reply(toFileAt: workspace.write(data))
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
        #expect(SafariRulesRequest.matches(["request": "rules"]))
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
            #expect(!SafariRulesRequest.matches(message), "\(String(describing: message))")
        }
    }
}

@Suite("Safari rules reply")
struct SafariRulesReplyTests {
    @Test
    func `An accepted document gives the rules of its policy`() throws {
        let compiled = try #require(SafariBlockingRules.compile(denyAds))
        
        let accepted = try reply(toDocument: SchemaCodec.encode(denyAds))
        
        #expect(accepted == .rules(compiled))
    }
    
    @Test
    func `No file leaves the installed rules, so a deletion lifts no block`() throws {
        let workspace = try Workspace()
        
        try expectRulesStay(reply(toFileAt: workspace.missing), because: .noPolicyFile)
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
        
        try expectRulesStay(reply(toFileAt: link), because: .refused(.unreadable))
    }
    
    @Test
    func `A policy over the rule limit leaves the installed rules`() throws {
        try expectRulesStay(
            SafariRulesReply(.accepted(denying(hostCount: 30_001))),
            because: .tooManyRules
        )
    }
    
    @Test
    func `An audit policy replaces the installed rules with an empty list`() throws {
        let audit = testPolicy(mode: .audit, denyAds.rules)
        
        let accepted = try reply(toDocument: SchemaCodec.encode(audit))
        
        #expect(try accepted.jsonString() == #"{"rules":[],"status":"rules"}"#)
    }
    
    // MARK: - Log text
    
    @Test
    func `Each reason is logged as fixed text`() {
        #expect(SafariRulesReply.Reason.noPolicyFile.logDescription == "no policy file")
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
