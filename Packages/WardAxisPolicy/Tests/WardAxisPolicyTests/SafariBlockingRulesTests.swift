//
//  SafariBlockingRulesTests.swift
//
//  Created on 22.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private func patterns(_ policy: SecurityPolicy) throws -> [String] {
    try #require(SafariBlockingRules.compile(policy)).rules.map(\.condition.regexFilter)
}

/// WebKit searches the serialized URL for the pattern, which has no syntax beyond a plain regex.
private func blocks(_ url: String, denying host: String) throws -> Bool {
    try patterns(testPolicy([.fixture(.deny, match: hostMatch(host))])).contains {
        url.range(of: $0, options: .regularExpression) != nil
    }
}

@Suite("Safari blocking rules")
struct SafariBlockingRulesTests {
    // MARK: - Shape
    
    @Test
    func `Each host gives one pattern, in keyword order, with IDs from 1`() throws {
        let compiled = try #require(SafariBlockingRules.compile(testPolicy([
            .fixture(.deny, match: hostMatch("zeta.example"), identifier: "r1"),
            .fixture(.deny, match: hostMatch("alpha.example"), identifier: "r2")
        ])))
        
        #expect(compiled.rules.map(\.condition.regexFilter) == [
            #"^[^:]+://+([^/]*[@.])?alpha\.example\.?[:/]"#,
            #"^[^:]+://+([^/]*[@.])?zeta\.example\.?[:/]"#
        ])
        #expect(compiled.rules.map(\.id) == [1, 2])
    }
    
    @Test
    func `Every rule blocks with priority 1 and names all eleven resource types`() throws {
        let compiled = try #require(SafariBlockingRules.compile(denyAds))
        let expected = [
            "main_frame", "sub_frame", "stylesheet", "script", "image", "font",
            "xmlhttprequest", "ping", "media", "websocket", "other"
        ]
        
        #expect(compiled.rules.count == 2)
        for rule in compiled.rules {
            #expect(rule.action.type == .block)
            #expect(rule.priority == 1)
            #expect(rule.condition.resourceTypes.map(\.rawValue).sorted() == expected.sorted())
        }
    }
    
    @Test
    func `A wildcard host and its apex give one pattern`() throws {
        let policy = testPolicy([.fixture(.deny, match: hostMatch("*.ads.example", "ads.example"))])
        
        #expect(try patterns(policy) == [#"^[^:]+://+([^/]*[@.])?ads\.example\.?[:/]"#])
    }
    
    @Test
    func `The order of the rules changes neither the rules nor their IDs`() throws {
        let rules = [
            PolicyRule.fixture(.deny, match: hostMatch("c.example"), identifier: "r1"),
            PolicyRule.fixture(.deny, match: hostMatch("a.example", "d.example"), identifier: "r2"),
            PolicyRule.fixture(.deny, match: hostMatch("*.b.example"), identifier: "r3")
        ]
        
        let compiled = try #require(SafariBlockingRules.compile(testPolicy(rules)))
        
        #expect(SafariBlockingRules.compile(testPolicy(rules.reversed())) == compiled)
        #expect(SafariBlockingRules.compile(testPolicy([rules[1], rules[2], rules[0]])) == compiled)
    }
    
    // MARK: - What gives no rule
    
    @Test(arguments: [
        testPolicy(mode: .audit, [.fixture(.deny, match: hostMatch("ads.example"))]),
        testPolicy([.fixture(.deny, match: hostMatch("ads.example"), enabled: false)]),
        testPolicy([.fixture(.deny, match: hostMatch("ads.example"), audit: true)]),
        testPolicy([.fixture(.allow, match: hostMatch("ads.example"))])
    ])
    func `A policy or rule that changes no traffic gives an empty rule list, not a refusal`(_ policy: SecurityPolicy) throws {
        let compiled = try #require(SafariBlockingRules.compile(policy))
        
        #expect(compiled.rules.isEmpty)
        #expect(compiled.skippedRuleCount == 0)
        #expect(compiled.defaultDenyNotExpressible == false)
    }
    
    @Test
    func `An entry that bypassed validation never reaches a pattern`() throws {
        let policy = testPolicy([.fixture(.deny, match: hostMatch(
            "ads.example", "*.com", "a^b.example", "a|b.example", "a*b.example", "||evil.example^",
            "https://evil.example/path", "evil.example/path", "Upper.example", ""
        ))])
        
        #expect(try patterns(policy) == [#"^[^:]+://+([^/]*[@.])?ads\.example\.?[:/]"#])
    }
    
    @Test
    func `The skipped count and the default deny flag come through from the keywords`() throws {
        let policy = testPolicy(defaultAction: .deny, [
            .fixture(.deny, match: PolicyMatch(transport: .tcp), identifier: "r1"),
            .fixture(.deny, match: PolicyMatch(destinationNetworks: ["198.51.100.0/24"]), identifier: "r2"),
            .fixture(.deny, match: hostMatch("ads.example"), identifier: "r3")
        ])
        
        let compiled = try #require(SafariBlockingRules.compile(policy))
        
        #expect(compiled.skippedRuleCount == 2)
        #expect(compiled.defaultDenyNotExpressible)
        #expect(compiled.rules.count == 1)
    }
    
    // MARK: - Limit
    
    @Test
    func `30,000 hosts give exactly 30,000 rules, and a second spelling of one of them adds none`() throws {
        let atLimit = denying(hostCount: 30_000)
        let repeated = testPolicy(atLimit.rules + [.fixture(.deny, match: hostMatch("*.h0.example"), identifier: "again")])
        
        let compiled = try #require(SafariBlockingRules.compile(atLimit))
        
        #expect(compiled.rules.count == 30_000)
        #expect(compiled.rules.map(\.id) == Array(1...30_000))
        #expect(Set(compiled.rules.map(\.condition.regexFilter)).count == 30_000)
        #expect(SafariBlockingRules.compile(repeated) == compiled)
    }
    
    @Test
    func `30,001 hosts are refused as a whole, never cut`() {
        let over = denying(hostCount: 30_001)
        
        #expect(SafariBlockingRules.compile(over) == nil)
    }
    
    // MARK: - Matching
    
    @Test(arguments: [
        "https://example.co/",
        "https://www.example.co:8443/x",
        "https://example.co./",
        "http://a.b.example.co./x?q=1",
        "wss://example.co/socket",
        "https://x@example.co/",
        "https://user:password@www.example.co:8443/",
        "https://x@example.co./",
        "https://other.test@example.co/"
    ])
    func `A denied host is blocked with a subdomain, a port, a trailing dot or user info`(_ url: String) throws {
        #expect(try blocks(url, denying: "example.co"))
    }
    
    @Test(arguments: [
        "https://example.com/",
        "https://notexample.co/",
        "https://example-co/",
        "https://examplexco/",
        "https://example.co.evil.test/",
        "https://example.co-evil.test/",
        "https://example.co_evil.test/",
        "https://example.co%2eevil.test/",
        "https://other.test/?q=@example.co/",
        "https://other.test/www.example.co/",
        "https://other.test/https://example.co/",
        "https://example.co@other.test/"
    ])
    func `A look-alike, or the host outside the authority's host, is not blocked`(_ url: String) throws {
        #expect(try !blocks(url, denying: "example.co"))
    }
    
    // MARK: - Wire format
    
    @Test
    func `The reply for a two host policy is the golden file the script test also reads`() throws {
        let golden = try String(decoding: Fixture.data("safari-rules-reply"), as: UTF8.self)
        let expected = golden.trimmingCharacters(in: .whitespacesAndNewlines)
        
        let workspace = try Workspace()
        let reply = SafariRulesReply(.accepted(denyAds), isWithdrawn: false, recordURL: workspace.record)
        
        #expect(try reply.jsonString() == expected)
    }
}
